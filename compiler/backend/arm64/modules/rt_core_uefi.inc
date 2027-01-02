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

    # --- HELPER_PRINT_STR(x0=cstr, x1=nl) (#171 NEON 16B strlen + single-syscall writev, #172 write-all) ---
    test rbx, HBIT_PRINT_STR
    jz .Larh_nl
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    WORDS
    .long 0xAA0103E7         # mov x7, x1 (nl flag)
    .long 0xAA0003E1         # mov x1, x0 (ptr)
    .long 0xD2800002         # mov x2, #0 (len)
    WORDS_END
    # Page-safe NEON 16-byte strlen
    mov r13, qword ptr [rip + g_code_len]   # .Lps_sl:
    WORDS
    .long 0x8B020023         # add x3, x1, x2
    .long 0x92402C64         # and x4, x3, #4095
    .long 0xF13FC09F         # cmp x4, #4080
    WORDS_END
    call a64_b_hi; mov r14, rax             # b.hi .Lps_sb
    WORDS
    .long 0x4C407060         # ld1 {v0.16b}, [x3]
    .long 0x6E31A801         # uminv b1, v0.16b
    .long 0x0E013C24         # umov w4, v1.b[0]
    WORDS_END
    mov edi, 4; call a64_emit_cbz_ph; mov r15, rax # cbz w4, .Lps_sb
    mov edi, 0x91004042; call a64_word_b_to_r13 # add x2, x2, #16 ; b .Lps_sl
    # .Lps_sb:
    mov edi, r14d; call a64_patch_b19_here
    mov edi, r15d; call a64_patch_b19_here
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x38626823; call a64_emit32    # ldrb w3, [x1, x2]
    mov edi, 3; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0x91000442; call a64_word_b_to_r13 # add x2, x2, #1 ; b .Lps_sb
    # .Lps_sd:
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 7; call a64_emit_cbnz_ph; push rax # [1] cbnz x7, .Lps_nl
    call a64_emit_stdout_write
    call a64_ret
    # .Lps_nl:
    pop rdi; call a64_patch_b19_here        # [1]
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .Larh_ps_win_uefi_nl
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Larh_ps_win_uefi_nl
    # POSIX: atomic writev(1, [{x1, x2}, {"\n", 1}], 2) with short-write / EINTR / EAGAIN loop
    WORDS
    .long 0xD100C3FF         # sub sp, sp, #48
    .long 0xA9000BE1         # stp x1, x2, [sp, #0]
    .long 0x52800149         # mov w9, #10 ('\n')
    .long 0x390083E9         # strb w9, [sp, #32]
    .long 0x910083E9         # add x9, sp, #32
    .long 0xD280002A         # mov x10, #1
    .long 0xA9012BE9         # stp x9, x10, [sp, #16]
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]   # .Lps_wv_loop:
    WORDS
    .long 0xD2800020         # mov x0, #1 (stdout)
    .long 0x910003E1         # mov x1, sp (iov)
    .long 0xD2800042         # mov x2, #2 (iovcnt)
    WORDS_END
    mov edi, 66; mov esi, 121; call a64_emit_syscall_checked # SYS_writev (Linux 66, macOS/FreeBSD 121)
    mov edi, 0xF100001F; call a64_word_b_le # cmp x0, #0 ; b.le .Lps_wv_err
    push rax                                # [err]
    WORDS
    .long 0xF94007E9         # ldr x9, [sp, #8] (iov[0].len)
    .long 0x9100052A         # add x10, x9, #1
    .long 0xEB0A001F         # cmp x0, x10
    WORDS_END
    call a64_b_hs; push rax                 # [done] all bytes including '\n' written!
    mov edi, 0xEB09001F; call a64_word_b_hs # cmp x0, x9 ; b.hs .Lps_wv_only_nl
    mov r14, rax
    WORDS
    .long 0xF94003EB         # ldr x11, [sp, #0]
    .long 0x8B00016B         # add x11, x11, x0
    .long 0xCB000129         # sub x9, x9, x0
    .long 0xA90027EB         # stp x11, x9, [sp, #0]
    WORDS_END
    mov edi, r13d; call a64_emit_b_to
    # .Lps_wv_only_nl:
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0x910083E1, 0xD2800022        # add x1, sp, #32 ; mov x2, #1
    call a64_emit_stdout_write
    call a64_emit_b_ph; mov r15, rax        # b .Lps_wv_done
    # .Lps_wv_err:
    mov rdi, qword ptr [rsp + 8]; call a64_patch_b19_here # [err]
    mov edi, 0xB100101F; call a64_word_b_eq # cmn x0, #4 (-EINTR)
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0xB1002C1F                     # cmn x0, #11 (Linux -EAGAIN)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 2f
1:  mov edi, 0xB1008C1F                     # cmn x0, #35 (macOS/FreeBSD -EAGAIN)
2:  call a64_word_b_ne; mov r14, rax        # b.ne .Lps_wv_fatal
    # poll(stdout, POLLOUT, -1)
    WORDS
    .long 0xD10043FF         # sub sp, sp, #16
    .long 0x52800029         # mov w9, #1
    .long 0xB90003E9         # str w9, [sp, #0]
    .long 0x52800089         # mov w9, #4 (POLLOUT)
    .long 0xB90007E9         # str w9, [sp, #4]
    .long 0x910003E0         # mov x0, sp
    .long 0xD2800021         # mov x1, #1
    WORDS_END
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 4f
    WORDS
    .long 0xD2800002         # mov x2, #0 (timeout=NULL)
    .long 0xD2800003         # mov x3, #0 (sigmask=NULL)
    .long 0xD2800104         # mov x4, #8 (sigsetsize)
    WORDS_END
    mov edi, 73; xor esi, esi; call a64_emit_syscall # Linux SYS_ppoll
    jmp 5f
3:  mov edi, 0x92800002; call a64_emit32    # mov x2, #-1
    xor edi, edi; mov esi, 230; call a64_emit_syscall # macOS SYS_poll
    jmp 5f
4:  mov edi, 0x92800002; call a64_emit32    # mov x2, #-1
    xor edi, edi; mov esi, 209; call a64_emit_syscall # FreeBSD SYS_poll
5:  mov edi, 0x910043FF; call a64_emit32    # add sp, sp, #16
    mov edi, r13d; call a64_emit_b_to
    # .Lps_wv_fatal:
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, 94; mov esi, 1; call a64_emit_syscall # exit_group(1) / exit(1)
    # .Lps_wv_done:
    pop rdi; call a64_patch_b19_here        # [done]
    pop rax                                 # discard [err]
    mov edi, r15d; call a64_patch_b26_here
    WORD_PAIR 0x9100C3FF, 0xD65F03C0        # add sp, sp, #48 ; ret
    jmp .Larh_nl
.Larh_ps_win_uefi_nl:
    # Windows/UEFI: copy into 512B stack buf + '\n' for len <= 511, else two writes
    mov edi, 0xF107FC5F; call a64_word_b_hi # cmp x2, #511 ; b.hi .Lps_wu_big
    mov r14, rax
    WORD_PAIR 0xD10803FF, 0xD2800003        # sub sp, sp, #512 ; mov x3, #0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB02007F; call a64_word_b_hs # cmp x3, x2 ; b.hs done_cp
    mov r15, rax
    WORD_PAIR 0x38636824, 0x38236BE4        # ldrb w4, [x1, x3] ; strb w4, [sp, x3]
    mov edi, 0x91000463; call a64_word_b_to_r13
    mov edi, r15d; call a64_patch_b19_here
    WORDS
    .long 0x52800149         # mov w9, #10
    .long 0x38226BE9         # strb w9, [sp, x2]
    .long 0x910003E1         # mov x1, sp
    .long 0x91000442         # add x2, x2, #1
    WORDS_END
    call a64_emit_stdout_write
    WORD_PAIR 0x910803FF, 0xD65F03C0        # add sp, sp, #512 ; ret
    # .Lps_wu_big:
    mov edi, r14d; call a64_patch_b19_here
    call a64_emit_stdout_write
    WORD_PAIR 0xD2800143, 0xF81F0FE3        # mov x3, #10 ; str x3, [sp, #-16]!
    WORD_PAIR 0x910003E1, 0xD2800022        # mov x1, sp ; mov x2, #1
    call a64_emit_stdout_write
    WORD_PAIR 0x910043FF, 0xD65F03C0        # add sp, sp, #16 ; ret

.Larh_nl:
    test rbx, HBIT_PRINT_NL
    jz .Larh_i64
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    WORD_PAIR 0xD2800143, 0xF81F0FE3  # mov x3, #10 ('\n') ; str x3, [sp, #-16]!
    WORD_PAIR 0x910003E1, 0xD2800022  # mov x1, sp ; mov x2, #1
    call a64_emit_stdout_write
    WORD_PAIR 0x910043FF, 0xD65F03C0  # add sp, sp, #16 ; ret

.Larh_i64:
    test rbx, HBIT_PRINT_I64
    jz .Larh_u64
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    # x0 = val, x1 = nl (0 or 1); sub sp, sp, #32; x1 = sp + 32 (cursor)
    WORDS
    .long 0xAA0103E7         # mov x7, x1 (nl flag)
    .long 0xD10083FF         # sub sp, sp, #32
    .long 0x910083E1         # add x1, sp, #32
    WORDS_END
    mov edi, 7; call a64_emit_cbz_ph; mov r14, rax
    WORD_PAIR 0x52800144, 0x381FFC24        # mov w4, #10 ('\n') ; strb w4, [x1, #-1]!
    mov edi, r14d; call a64_patch_b19_here
    WORDS
    .long 0xD2800005         # mov x5, #0
    .long 0xD2800146         # mov x6, #10
    .long 0xF100001F         # cmp x0, #0
    WORDS_END
    call a64_b_ge     # b.ge pos
    mov r14, rax
    WORD_PAIR 0xD2800025, 0xCB0003E0  # mov x5, #1 ; neg x0, x0 (unsigned magnitude works for i64.MIN too!)
    mov edi, r14d; call a64_patch_b19_here
    # Digit loop (do-while using udiv so 2^63 works for i64.MIN!)
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    .long 0x9AC60803         # udiv x3, x0, x6
    .long 0x9B068064         # msub x4, x3, x6, x0 (rem = x0 - x3*10)
    .long 0x9100C084         # add x4, x4, #'0'
    .long 0x381FFC24         # strb w4, [x1, #-1]!
    .long 0xAA0303E0         # mov x0, x3
    WORDS_END
    call a64_cbnz_x0
    call a64_patch_b19_r13
    # If x5 != 0, prepend '-'
    mov edi, 5; call a64_emit_cbz_ph
    mov r14, rax
    WORD_PAIR 0xD28005A4, 0x381FFC24  # mov x4, #45 ('-') ; strb w4, [x1, #-1]!
    mov edi, r14d; call a64_patch_b19_here
    # len = (sp + 32) - x1
    WORD_PAIR 0x910083E2, 0xCB010042  # add x2, sp, #32 ; sub x2, x2, x1
    call a64_emit_stdout_write
    WORD_PAIR 0x910083FF, 0xD65F03C0  # add sp, sp, #32 ; ret

.Larh_u64:
    test rbx, HBIT_PRINT_U64
    jz .Larh_f64
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_U64 * 8], rax
    WORDS
    .long 0xAA0103E7         # mov x7, x1 (nl flag)
    .long 0xD10083FF         # sub sp, sp, #32
    .long 0x910083E1         # add x1, sp, #32
    WORDS_END
    mov edi, 7; call a64_emit_cbz_ph; mov r14, rax
    WORD_PAIR 0x52800144, 0x381FFC24        # mov w4, #10 ('\n') ; strb w4, [x1, #-1]!
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xD2800146; call a64_emit32  # mov x6, #10
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    .long 0x9AC60803         # udiv x3, x0, x6
    .long 0x9B068064         # msub x4, x3, x6, x0
    .long 0x9100C084         # add x4, x4, #'0'
    .long 0x381FFC24         # strb w4, [x1, #-1]!
    .long 0xAA0303E0         # mov x0, x3
    WORDS_END
    call a64_cbnz_x0
    call a64_patch_b19_r13
    WORD_PAIR 0x910083E2, 0xCB010042  # add x2, sp, #32 ; sub x2, x2, x1
    call a64_emit_stdout_write
    WORD_PAIR 0x910083FF, 0xD65F03C0  # add sp, sp, #32 ; ret

.Larh_f64:
    test rbx, HBIT_PRINT_F64
    jz .Larh_bool
    # Emit local f64_fmt_dragon4(x0=f64_bits, x1=dst) -> x0=end_ptr (#247 shortest round-trip)
    mov r13, qword ptr [rip + g_code_len]
    call a64_emit_f64_fmt_dragon4
    # --- HELPER_PRINT_F64(x0=f64_bits, x1=nl) (#171 atomic println, #172 write-all, #247 Dragon4) ---
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_F64 * 8], rax
    WORDS
    .long 0xA9BF7BFD         # stp x29, x30, [sp, #-16]!
    .long 0xD10143FF         # sub sp, sp, #80 ([0..63]=buf, [64]=nl)
    .long 0xF90023E1         # str x1, [sp, #64] (save nl flag, #171)
    .long 0x910003E1         # mov x1, sp (dst buf)
    WORDS_END
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x94000000; call a64_emit32    # bl f64_fmt_dragon4
    mov edi, r14d; mov esi, r13d; call a64_patch_b26
    mov edi, 0xF94023EA; call a64_emit32    # ldr x10, [sp, #64] (nl flag, #171)
    mov edi, 10; call a64_emit_cbz_ph; mov r14, rax
    WORD_PAIR 0x52800144, 0x38001404        # mov w4, #10 ('\n') ; strb w4, [x0], #1
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0x910003E1, 0xCB010002        # mov x1, sp ; sub x2, x0, x1
    call a64_emit_stdout_write
    WORDS
    .long 0x910143FF         # add sp, sp, #80
    .long 0xA8C17BFD         # ldp x29, x30, [sp], #16
    .long 0xD65F03C0         # ret
    WORDS_END

.Larh_bool:
    test rbx, HBIT_PRINT_BOOL
    jz .Larh_panic
    lea rdi, [rip + .La64_s_true_nl];  mov esi, 5; call a64_add_rodata; mov r13d, eax
    lea rdi, [rip + .La64_s_false_nl]; mov esi, 6; call a64_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    mov edi, 0xAA0103E7; call a64_emit32    # mov x7, x1 (nl flag, #171)
    call a64_cbz_x0
    mov r15, rax
    mov edi, 1; mov esi, r13d; call a64_emit_adr_rodata
    mov edi, 0xD2800082; call a64_word_b    # mov x2, #4
    push rax
    mov edi, r15d; call a64_patch_b19_here
    mov edi, 1; mov esi, r14d; call a64_emit_adr_rodata
    mov edi, 0xD28000A2; call a64_emit32    # mov x2, #5
    pop rdi; call a64_patch_b26_here
    mov edi, 0x8B070042; call a64_emit32    # add x2, x2, x7 (include '\n' if nl==1)
    call a64_emit_stdout_write
    call a64_ret    # ret

.Larh_panic:
    test rbx, HBIT_PANIC
    jz .Larh_trap
    call a64_emit_panic_helper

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

# a64_emit_f64_fmt_dragon4(): emits self-contained ARM64 Dragon4 shortest round-trip IEEE-754 f64 formatter (#247)
# Runtime ABI: x0 = f64_bits, x1 = dst_buf -> x0 = end_ptr (preserves x19..x30, sp, and all d0..d31)
# Uses exact 16-limb (1024-bit) stack BigInt arithmetic (0 rodata tables, 0 relocations).
# Fixed notation for -4 <= exp10 <= 14 (1e-4 <= |v| < 1e15); scientific notation otherwise.
a64_emit_f64_fmt_dragon4:
    WORDS
    .long 0xD374FC02, 0x92402842, 0xF11FFC5F, 0x54000401, 0xD374CC03, 0xB4000123, 0x528009C4, 0x38001424
    .long 0x52800C24, 0x38001424, 0x528009C4, 0x38001424, 0xAA0103E0, 0xD65F03C0, 0xB6F80060, 0x528005A4
    .long 0x38001424, 0x52800924, 0x38001424, 0x52800DC4, 0x38001424, 0x52800CC4, 0x38001424, 0x52800D24
    .long 0x38001424, 0x52800DC4, 0x38001424, 0x52800D24, 0x38001424, 0x52800E84, 0x38001424, 0x52800F24
    .long 0x38001424, 0xAA0103E0, 0xD65F03C0, 0xD37FF803, 0xB50000A3, 0x52800604, 0x38001424, 0xAA0103E0
    .long 0xD65F03C0, 0xA9BA7BFD, 0xA90153F3, 0xA9025BF5, 0xA90363F7, 0xA9046BF9, 0xA90573FB, 0xD10A83FF
    .long 0xAA0103F3, 0xB6F80060, 0x528005A4, 0x38001664, 0x9240CC04, 0xB4000102, 0xB24C009C, 0xD110CC5B
    .long 0xD2800003, 0xB50000E4, 0xF100045F, 0x9A9F97E3, 0x14000004, 0xAA0403FC, 0x9280863B, 0xD2800003
    .long 0xF240039F, 0x9A9F17F9, 0xDAC01385, 0xD28007E6, 0xCB0500C5, 0x8B050365, 0xD2868826, 0xF2A00026
    .long 0x9B067CA5, 0x9352FCB4, 0xB40000A3, 0xD37EF785, 0xD2800086, 0xD2800047, 0x14000004, 0xD37FFB85
    .long 0xD2800046, 0xD2800027, 0xF90003E5, 0xF90043E6, 0xF90083E7, 0xD2800028, 0xF900C3E8, 0xD2800035
    .long 0xD2800036, 0xD2800037, 0xD2800038, 0xEB14037C, 0x5400024B, 0x540002C0, 0x910003E0, 0xAA1503E1
    .long 0xAA1C03E2, 0x940000F8, 0xAA0003F5, 0x910403E0, 0xAA1703E1, 0xAA1C03E2, 0x940000F3, 0xAA0003F7
    .long 0x910603E0, 0xAA1803E1, 0xAA1C03E2, 0x940000EE, 0xAA0003F8, 0x14000006, 0xCB1C03E2, 0x910203E0
    .long 0xAA1603E1, 0x940000E8, 0xAA0003F6, 0xF100029F, 0x5400010B, 0x540002E0, 0x910203E0, 0xAA1603E1
    .long 0xAA1403E2, 0x94000125, 0xAA0003F6, 0x14000011, 0xCB1403FC, 0x910003E0, 0xAA1503E1, 0xAA1C03E2
    .long 0x9400011E, 0xAA0003F5, 0x910403E0, 0xAA1703E1, 0xAA1C03E2, 0x94000119, 0xAA0003F7, 0x910603E0
    .long 0xAA1803E1, 0xAA1C03E2, 0x94000114, 0xAA0003F8, 0x910803E0, 0x910003E1, 0xAA1503E2, 0x910403E3
    .long 0xAA1703E4, 0x9400013B, 0xAA0003E1, 0x910803E0, 0x910203E2, 0xAA1603E3, 0x94000124, 0xF100001F
    .long 0x5400006C, 0x5400012B, 0xB4000119, 0x910203E0, 0xAA1603E1, 0xD2800142, 0x940000EF, 0xAA0003F6
    .long 0x91000694, 0x17FFFFEB, 0xD280001A, 0x910003E0, 0xAA1503E1, 0xD2800142, 0x940000E7, 0xAA0003F5
    .long 0x910403E0, 0xAA1703E1, 0xD2800142, 0x940000E2, 0xAA0003F7, 0x910603E0, 0xAA1803E1, 0xD2800142
    .long 0x940000DD, 0xAA0003F8, 0xD280001B, 0x910003E0, 0xAA1503E1, 0x910203E2, 0xAA1603E3, 0x94000103
    .long 0xF100001F, 0x5400012B, 0x910003E0, 0xAA1503E1, 0x910203E2, 0xAA1603E3, 0x94000129, 0xAA0003F5
    .long 0x9100077B, 0x17FFFFF2, 0x910003E0, 0xAA1503E1, 0x910603E2, 0xAA1803E3, 0x940000F4, 0xD280001C
    .long 0xF100001F, 0x5400006B, 0x5400006C, 0xB4000059, 0xD280003C, 0x910803E0, 0x910003E1, 0xAA1503E2
    .long 0x910403E3, 0xAA1703E4, 0x940000FA, 0xAA0003E1, 0x910803E0, 0x910203E2, 0xAA1603E3, 0x940000E3
    .long 0xF100001F, 0x5400006C, 0x5400006B, 0xB4000059, 0xB27F039C, 0xB400035C, 0xF100079F, 0x54000260
    .long 0xF1000B9F, 0x54000200, 0x910803E0, 0x910003E1, 0xAA1503E2, 0x910003E3, 0xAA1503E4, 0x940000E5
    .long 0xAA0003E1, 0x910803E0, 0x910203E2, 0xAA1603E3, 0x940000CE, 0xF100001F, 0x5400008B, 0x5400004C
    .long 0x3600005B, 0x9100077B, 0x910A03E4, 0x1100C365, 0x383A6885, 0x9100075A, 0x14000006, 0x910A03E4
    .long 0x1100C365, 0x383A6885, 0x9100075A, 0x17FFFFA8, 0xD1000694, 0x910A03EA, 0xB100129F, 0x540005AB
    .long 0xF1003A9F, 0x5400056C, 0xF100029F, 0x540002EB, 0x9100068B, 0xD280000C, 0xEB0B019F, 0x54000122
    .long 0xEB1A019F, 0x54000062, 0x386C6944, 0x14000002, 0x52800604, 0x38001664, 0x9100058C, 0x17FFFFF7
    .long 0xEB1A017F, 0x540007E2, 0x528005C4, 0x38001664, 0xEB1A019F, 0x54000762, 0x386C6944, 0x38001664
    .long 0x9100058C, 0x17FFFFFB, 0x52800604, 0x38001664, 0x528005C4, 0x38001664, 0xCB1403EB, 0xD100056B
    .long 0xB40000AB, 0x52800604, 0x38001664, 0xD100056B, 0x17FFFFFC, 0xD280000C, 0xEB1A019F, 0x54000522
    .long 0x386C6944, 0x38001664, 0x9100058C, 0x17FFFFFB, 0x39400144, 0x38001664, 0xF100075F, 0x54000149
    .long 0x528005C4, 0x38001664, 0xD280002C, 0xEB1A019F, 0x540000A2, 0x386C6944, 0x38001664, 0x9100058C
    .long 0x17FFFFFB, 0x52800CA4, 0x38001664, 0xF100029F, 0x5400006B, 0x52800564, 0x14000003, 0x528005A4
    .long 0xCB1403F4, 0x38001664, 0xD2800C8B, 0xEB0B029F, 0x540000A3, 0x9ACB0A8C, 0x9B0BD194, 0x1100C184
    .long 0x38001664, 0xD280014B, 0x9ACB0A8C, 0x9B0BD194, 0x1100C184, 0x38001664, 0x1100C284, 0x38001664
    .long 0xAA1303E0, 0x910A83FF, 0xA94573FB, 0xA9446BF9, 0xA94363F7, 0xA9425BF5, 0xA94153F3, 0xA8C67BFD
    .long 0xD65F03C0, 0xB4000642, 0xD346FC43, 0x92401444, 0xB5000224, 0x8B030025, 0xAA0103E6, 0xF10004C6
    .long 0x540000AB, 0xF8667807, 0x8B0300C8, 0xF8287807, 0x17FFFFFB, 0xD2800006, 0xEB0300DF, 0x54000082
    .long 0xF826781F, 0x910004C6, 0x17FFFFFC, 0xAA0503E0, 0xD65F03C0, 0xD2800809, 0xCB040129, 0x8B030025
    .long 0xD1000426, 0xF8667807, 0x9AC924E8, 0xB4000068, 0xF8257808, 0x910004A5, 0xB4000166, 0xD10004CA
    .long 0xF86A780B, 0x9AC420E7, 0x9AC9256C, 0xAA0C00E7, 0x8B0300C8, 0xF8287807, 0xAA0B03E7, 0xAA0A03E6
    .long 0x17FFFFF6, 0x9AC420E7, 0xF8237807, 0xD2800006, 0xEB0300DF, 0x54000082, 0xF826781F, 0x910004C6
    .long 0x17FFFFFC, 0xAA0503E0, 0xD65F03C0, 0xAA0103E0, 0xD65F03C0, 0xD2800003, 0xD2800004, 0xEB01009F
    .long 0x54000122, 0xF8647805, 0x9B027CA6, 0x9BC27CA7, 0xAB0300C6, 0x9A1F00E3, 0xF8247806, 0x91000484
    .long 0x17FFFFF7, 0xB4000063, 0xF8217803, 0x91000421, 0xAA0103E0, 0xD65F03C0, 0xA9BE7BFD, 0xA90153F3
    .long 0xAA0003F3, 0xAA0203F4, 0xAA0103E0, 0xF1006E9F, 0x5400014B, 0xD280F3A2, 0xF2BF4202, 0xF2D8F262
    .long 0xF2ECECA2, 0xAA0003E1, 0xAA1303E0, 0x97FFFFE2, 0xD1006E94, 0x17FFFFF6, 0xB4000134, 0xD2800022
    .long 0xD28000A3, 0x9B037C42, 0xF1000694, 0x54FFFFC1, 0xAA0003E1, 0xAA1303E0, 0x97FFFFD7, 0xA94153F3
    .long 0xA8C27BFD, 0xD65F03C0, 0xEB03003F, 0x540001A3, 0x540001C8, 0xAA0103E4, 0xF1000484, 0x540000EB
    .long 0xF8647805, 0xF8647846, 0xEB0600BF, 0x540000A3, 0x540000C8, 0x17FFFFF9, 0xD2800000, 0xD65F03C0
    .long 0x92800000, 0xD65F03C0, 0xD2800020, 0xD65F03C0, 0xEB04005F, 0x9A842045, 0xD2800006, 0xD280000A
    .long 0xEB0500DF, 0x54000222, 0xD2800007, 0xEB0200DF, 0x54000042, 0xF8667827, 0xD2800008, 0xEB0400DF
    .long 0x54000042, 0xF8667868, 0xAB0800E9, 0x9A9F37EB, 0xAB0A0129, 0x9A9F37EC, 0xAA0C016A, 0xF8267809
    .long 0x910004C6, 0x17FFFFEF, 0xB400006A, 0xF825780A, 0x910004A5, 0xAA0503E0, 0xD65F03C0, 0xD2800004
    .long 0xD2800005, 0xEB0100BF, 0x540001C2, 0xF8657806, 0xD2800007, 0xEB0300BF, 0x54000042, 0xF8657847
    .long 0xEB0700C8, 0x9A9F27E9, 0xEB040108, 0x9A9F27EA, 0xAA0A0124, 0xF8257808, 0x910004A5, 0x17FFFFF2
    .long 0xF100043F, 0x540000C9, 0xD1000425, 0xF8657806, 0xB5000066, 0xAA0503E1, 0x17FFFFFA, 0xAA0103E0
    .long 0xD65F03C0
    WORDS_END
    ret

# a64_emit_panic_helper(): emits __rt_panic(x0=msg, x1=packed_loc, x2=file_path, x3=fn_name_or_0)
# Writes full panic message (#640) + optional source location (#547) to stderr/ConOut and aborts (101 / EFI_ABORTED).
# Safe if optional location args are 0/null (prints "error: panic: <msg>\n" without dereferencing).
a64_emit_panic_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 96
    push rbx
    push r12
    push r13
    push r14
    push r15

    lea rdi, [rip + .La64_t_panic]; mov esi, 14; call a64_add_rodata; mov dword ptr [rbp - 4],  eax
    lea rdi, [rip + .La64_t_at];    mov esi, 4;  call a64_add_rodata; mov dword ptr [rbp - 8],  eax
    lea rdi, [rip + .La64_t_fn];    mov esi, 14; call a64_add_rodata; mov dword ptr [rbp - 12], eax
    lea rdi, [rip + .La64_t_def];   mov esi, 14; call a64_add_rodata; mov dword ptr [rbp - 16], eax
    lea rdi, [rip + .La64_p_later]; mov esi, 9;  call a64_add_rodata; mov dword ptr [rbp - 20], eax

    # Local sub-helper 1: panic_cstr(x1=cstr) -> computes strlen into x2, falls through to panic_wr
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 24], rax
    mov edi, 0xD2800002; call a64_emit32     # mov x2, #0
    mov edi, 1; call a64_emit_cbz_ph         # cbz x1, panic_wr (x2==0 -> returns immediately)
    mov r14, rax
    mov r15, qword ptr [rip + g_code_len]    # .Lpc_lp:
    mov edi, 0x38626829; call a64_word_cbz_x9 # ldrb w9, [x1, x2] ; cbz x9, panic_wr
    push rax                                 # [pc_done]
    mov edi, 0x91000442; call a64_emit32     # add x2, x2, #1
    mov edi, r15d; call a64_emit_b_to        # b .Lpc_lp

    # Local sub-helper 2: panic_wr(x1=buf, x2=len) (r12) — preserves x19..x28, sp
    mov r12, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19_here
    pop rdi; call a64_patch_b19_here         # [pc_done]
    mov edi, 2; call a64_emit_cbz_ph         # cbz x2, .Lpw_ret
    mov r14, rax
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .Lapw_uefi
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lapw_win
    # POSIX stderr write-all loop with short-write and -EINTR retry
    mov r15, qword ptr [rip + g_code_len]    # .Lpw_lp:
    mov edi, 0xD2800040; call a64_emit32     # mov x0, #2 (stderr)
    mov edi, 64; mov esi, 4; call a64_emit_syscall_checked # SYS_write
    mov edi, 0xF100001F; call a64_word_b_le  # cmp x0, #0 ; b.le .Lpw_err
    push rax                                 # [err]
    WORD_PAIR 0x8B000021, 0xEB000042         # add x1, x1, x0 ; subs x2, x2, x0
    call a64_b_hi                            # b.hi .Lpw_lp
    mov edi, eax; mov esi, r15d; call a64_patch_b19
    call a64_emit_b_ph; push rax             # [done] b .Lpw_ret
    mov rdi, qword ptr [rsp + 8]; call a64_patch_b19_here # [err]
    mov edi, 0xB100101F; call a64_word_b_eq  # cmn x0, #4 (-EINTR) ; b.eq .Lpw_lp
    mov edi, eax; mov esi, r15d; call a64_patch_b19
    pop rdi; call a64_patch_b26_here         # [done]
    pop rax                                  # discard [err]
    jmp .Lapw_ret
.Lapw_uefi:
    mov edi, 0xA9BF7BFD; call a64_emit32     # stp x29, x30, [sp, #-16]!
    mov edi, HELPER_UEFI_WRITE; mov esi, HBIT_UEFI_WRITE; call a64_emit_bl_helper
    mov edi, 0xA8C17BFD; call a64_emit32     # ldp x29, x30, [sp], #16
    jmp .Lapw_ret
.Lapw_win:
    mov edi, 0xA9BF7BFD; call a64_emit32     # stp x29, x30, [sp, #-16]!
    mov edi, -12; call a64_emit_win_write_fd
    mov edi, 0xA8C17BFD; call a64_emit32     # ldp x29, x30, [sp], #16
.Lapw_ret:
    mov edi, r14d; call a64_patch_b19_here
    call a64_ret

    # Local sub-helper 3: panic_num(x10=dst, x11=unsigned_val) (r13) -> appends decimal digits, advances x10
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    .long 0xD10083FF         # sub sp, sp, #32
    .long 0x910083EC         # add x12, sp, #32
    .long 0xD280014D         # mov x13, #10
    WORDS_END
    mov r15, qword ptr [rip + g_code_len]
    WORDS
    .long 0x9ACD096E         # udiv x14, x11, x13
    .long 0x9B0DADCF         # msub x15, x14, x13, x11
    .long 0x9100C1EF         # add x15, x15, #'0'
    .long 0x381FFD8F         # strb w15, [x12, #-1]!
    .long 0xAA0E03EB         # mov x11, x14
    WORDS_END
    mov edi, 11; call a64_emit_cbnz_ph
    mov edi, eax; mov esi, r15d; call a64_patch_b19
    mov edi, 0x910083EE; call a64_emit32     # add x14, sp, #32
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0xEB0E019F; call a64_word_b_ge  # cmp x12, x14 ; b.ge done
    mov r14, rax
    WORD_PAIR 0x3840158F, 0x3800154F         # ldrb w15, [x12], #1 ; strb w15, [x10], #1
    mov edi, r15d; call a64_emit_b_to
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0x910083FF, 0xD65F03C0         # add sp, sp, #32 ; ret

    # --- __rt_panic entry ---
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_PANIC * 8], rax
    WORDS
    .long 0xD10103FF         # sub sp, sp, #64 ([sp..sp+63] scratch for ":line:col" / ")\n")
    .long 0xAA0003F3         # mov x19, x0 (msg)
    .long 0xAA0103F4         # mov x20, x1 (packed_loc)
    .long 0xAA0203F5         # mov x21, x2 (file_path)
    .long 0xAA0303F6         # mov x22, x3 (fn_name)
    WORDS_END

    # Write "error: panic: " + full msg (#640)
    mov edi, 1; mov esi, dword ptr [rbp - 4]; call a64_emit_adr_rodata
    mov edi, 0xD28001C2; call a64_emit32     # mov x2, #14
    mov esi, r12d; call .Lap_bl              # bl panic_wr
    mov edi, 0xAA1303E1; call a64_emit32     # mov x1, x19
    mov esi, dword ptr [rbp - 24]; call .Lap_bl # bl panic_cstr

    # Check optional location args (#547): x20 != 0, (x20 >> 30) == 0, x21 != 0, [x21] != 0
    mov edi, 20; call a64_emit_cbz_ph; mov qword ptr [rbp - 32], rax
    mov edi, 0xD35EFE89; call a64_emit32     # lsr x9, x20, #30
    mov edi, 9; call a64_emit_cbnz_ph; mov qword ptr [rbp - 40], rax
    mov edi, 21; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax
    mov edi, 0x394002A9; call a64_word_cbz_x9 # ldrb w9, [x21] ; cbz x9, .no_loc
    mov qword ptr [rbp - 56], rax

    # Branch on TRAP_REL_FLAG (bit 29): tbnz w20, #29, .rel_loc
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 72], rax
    mov edi, 0x37E80014; call a64_emit32     # tbnz w20, #29, .

    # Debug: " at <file>:<line>:<col>[ or later]\n"
    mov edi, 1; mov esi, dword ptr [rbp - 8]; call a64_emit_adr_rodata
    mov edi, 0xD2800082; call a64_emit32     # mov x2, #4
    mov esi, r12d; call .Lap_bl
    mov edi, 0xAA1503E1; call a64_emit32     # mov x1, x21
    mov esi, dword ptr [rbp - 24]; call .Lap_bl
    WORDS
    .long 0x910003EA         # mov x10, sp
    .long 0x5280074C         # mov w12, #58 (':')
    .long 0x3800154C         # strb w12, [x10], #1
    .long 0xD34C728B         # ubfx x11, x20, #12, #17 (line)
    .long 0x320043E9         # orr w9, wzr, #0x1FFFF (TRAP_LINE_MAX)
    .long 0xEB09017F         # cmp x11, x9
    .long 0x9A9F17F7         # cset x23, eq
    WORDS_END
    mov esi, r13d; call .Lap_bl              # bl panic_num
    WORDS
    .long 0x5280074C         # mov w12, #58 (':')
    .long 0x3800154C         # strb w12, [x10], #1
    .long 0x92402E8B         # and x11, x20, #0xFFF (col)
    .long 0xF13FFD7F         # cmp x11, #4095
    .long 0x9A9F16F7         # csinc x23, x23, xzr, ne
    WORDS_END
    mov esi, r13d; call .Lap_bl              # bl panic_num
    WORD_PAIR 0x910003E1, 0xCB010142         # mov x1, sp ; sub x2, x10, x1
    mov esi, r12d; call .Lap_bl
    mov edi, 23; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 1; mov esi, dword ptr [rbp - 20]; call a64_emit_adr_rodata
    mov edi, 0xD2800122; call a64_emit32     # mov x2, #9 (" or later")
    mov esi, r12d; call .Lap_bl
    mov edi, r14d; call a64_patch_b19_here
    call a64_emit_b_ph; mov qword ptr [rbp - 80], rax # b .no_loc (writes "\n" + aborts)

    # .rel_loc: patch tbnz w20, #29
    mov edi, dword ptr [rbp - 72]
    mov rsi, qword ptr [rip + g_code_len]
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, esi; sub ecx, edi; sar ecx, 2; and ecx, 0x3FFF; shl ecx, 5
    or dword ptr [rax + rdi], ecx
    # Release: " in function '<fn>' (defined at <file>:<line>[ or later])\n"
    mov edi, 22; call a64_emit_cbz_ph; mov qword ptr [rbp - 64], rax
    mov edi, 1; mov esi, dword ptr [rbp - 12]; call a64_emit_adr_rodata
    mov edi, 0xD28001C2; call a64_emit32     # mov x2, #14 (" in function '")
    mov esi, r12d; call .Lap_bl
    mov edi, 0xAA1603E1; call a64_emit32     # mov x1, x22 (fn_name)
    mov esi, dword ptr [rbp - 24]; call .Lap_bl
    mov edi, 1; mov esi, dword ptr [rbp - 16]; call a64_emit_adr_rodata
    mov edi, 0xD28001C2; call a64_emit32     # mov x2, #14 ("' (defined at ")
    mov esi, r12d; call .Lap_bl
    mov edi, 0xAA1503E1; call a64_emit32     # mov x1, x21 (file_path)
    mov esi, dword ptr [rbp - 24]; call .Lap_bl
    WORDS
    .long 0x910003EA         # mov x10, sp
    .long 0x5280074C         # mov w12, #58 (':')
    .long 0x3800154C         # strb w12, [x10], #1
    .long 0xD34C728B         # ubfx x11, x20, #12, #17 (line)
    .long 0x320043E9         # orr w9, wzr, #0x1FFFF (TRAP_LINE_MAX)
    .long 0xEB09017F         # cmp x11, x9
    .long 0x9A9F17F7         # cset x23, eq
    WORDS_END
    mov esi, r13d; call .Lap_bl              # bl panic_num
    WORD_PAIR 0x910003E1, 0xCB010142         # mov x1, sp ; sub x2, x10, x1
    mov esi, r12d; call .Lap_bl
    mov edi, 23; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 1; mov esi, dword ptr [rbp - 20]; call a64_emit_adr_rodata
    mov edi, 0xD2800122; call a64_emit32     # mov x2, #9 (" or later")
    mov esi, r12d; call .Lap_bl
    mov edi, r14d; call a64_patch_b19_here
    WORDS
    .long 0x52800529         # mov w9, #41 (')')
    .long 0x390003E9         # strb w9, [sp, #0]
    .long 0x52800149         # mov w9, #10 ('\n')
    .long 0x390007E9         # strb w9, [sp, #1]
    .long 0x910003E1         # mov x1, sp
    .long 0xD2800042         # mov x2, #2
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 88], rax # b .abort_write

    # .no_loc (and debug trailing '\n'):
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, dword ptr [rbp - 80]; call a64_patch_b26
    WORDS
    .long 0x52800149         # mov w9, #10 ('\n')
    .long 0x390003E9         # strb w9, [sp, #0]
    .long 0x910003E1         # mov x1, sp
    .long 0xD2800022         # mov x2, #1
    WORDS_END

    # .abort_write:
    mov edi, dword ptr [rbp - 88]; call a64_patch_b26_here
    call a64_emit_stderr_abort

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.Lap_bl:
    push rsi
    mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, 0x94000000                      # bl .
    call a64_emit32
    pop rdi
    pop rsi
    jmp a64_patch_b26

SEC_RODATA
.La64_p_later:  .ascii " or later"
SEC_TEXT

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
    mov edi, 0x3840156C; call a64_word_cbz_x12    # ldrb w12, [x11], #1
    mov r14, rax
    mov edi, 0x3800154C; call a64_word_b    # strb w12, [x10], #1
    call a64_patch_b26_r12
    mov edi, r14d; call a64_patch_b19_here
    call a64_ret    # ret

    #   num(x10=dst, x11=signed_val) -> appends decimal, advances x10 (uses x12..x15, sp-32)
    mov r13, qword ptr [rip + g_code_len]   # r13 = num_off
    WORD_PAIR 0xD10083FF, 0x910083EC  # sub sp, sp, #32 ; add x12, sp, #32 (rev cursor)
    WORD_PAIR 0xD280014D, 0xF100017F  # mov x13, #10 ; cmp x11, #0
    call a64_b_ge     # b.ge pos
    mov r14, rax
    WORD_PAIR 0xD28005AE, 0x3800154E  # mov x14, #45 ('-') ; strb w14, [x10], #1
    mov edi, 0xCB0B03EB; call a64_emit32  # neg x11, x11
    mov edi, r14d; call a64_patch_b19_here
    mov r15, qword ptr [rip + g_code_len]   # digit loop
    WORDS
    .long 0x9ACD096E         # udiv x14, x11, x13
    .long 0x9B0DADCF         # msub x15, x14, x13, x11
    .long 0x9100C1EF         # add x15, x15, #'0'
    .long 0x381FFD8F         # strb w15, [x12, #-1]!
    .long 0xAA0E03EB         # mov x11, x14
    WORDS_END
    mov edi, 11; call a64_emit_cbnz_ph
    mov edi, eax; mov esi, r15d; call a64_patch_b19
    # Copy [x12 .. sp+32) into x10
    mov edi, 0x910083EE; call a64_emit32    # add x14, sp, #32
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0xEB0E019F; call a64_word_b_ge    # cmp x12, x14 ; b.ge done
    mov r14, rax
    WORD_PAIR 0x3840158F, 0x3800154F  # ldrb w15, [x12], #1 ; strb w15, [x10], #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r15d; call a64_patch_b26
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0x910083FF, 0xD65F03C0  # add sp, sp, #32 ; ret

    # --- __rt_trap entry ---
    # Save x0..x4 into x19..x23; allocate 1024B stack buffer (sp); x10 = sp
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_TRAP * 8], rax
    mov qword ptr [rbp - 56], rax           # save __rt_trap entry offset

    WORDS
    .long 0xD11003FF         # sub sp, sp, #1024
    .long 0xAA0003F3         # mov x19, x0 (code)
    .long 0xAA0103F4         # mov x20, x1 (index)
    .long 0xAA0203F5         # mov x21, x2 (len)
    .long 0xAA0303F6         # mov x22, x3 (fn_name)
    .long 0xAA0403F7         # mov x23, x4 (mod_path)
    .long 0x910003EA         # mov x10, sp
    WORDS_END

    # "error: "
    mov edi, 11; mov esi, dword ptr [rbp - 4]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; call a64_bl_to

    # Select kind string by (x19 >> 30) & 3 -> x9
    mov edi, 0xD35E7E69; call a64_emit32    # ubfx x9, x19, #30, #2
    mov edi, 11; mov esi, dword ptr [rbp - 8];  call a64_emit_adr_rodata   # ovf
    mov edi, 0xF100053F; call a64_word_b_ne    # cmp x9, #1
    push rax
    mov edi, 11; mov esi, dword ptr [rbp - 12]; call a64_emit_adr_rodata   # idx
    pop rdi; call a64_patch_b19_here
    mov edi, 0xF100093F; call a64_word_b_ne    # cmp x9, #2
    push rax
    mov edi, 11; mov esi, dword ptr [rbp - 16]; call a64_emit_adr_rodata   # div
    pop rdi; call a64_patch_b19_here
    mov edi, 0xF1000D3F; call a64_word_b_ne    # cmp x9, #3
    push rax
    mov edi, 11; mov esi, dword ptr [rbp - 20]; call a64_emit_adr_rodata   # shf
    pop rdi; call a64_patch_b19_here
    mov rbx, qword ptr [rip + g_code_len]; call a64_bl_to

    # If kind == 1 (TRAP_INDEX - 1): append " (index <x20>, length <x21>)"
    mov edi, 0xF100053F; call a64_word_b_ne    # cmp x9, #1
    mov qword ptr [rbp - 64], rax
    mov edi, 11; mov esi, dword ptr [rbp - 24]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; call a64_bl_to
    mov edi, 0xAA1403EB; call a64_emit32    # mov x11, x20
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r13d; call a64_patch_b26
    mov edi, 11; mov esi, dword ptr [rbp - 28]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; call a64_bl_to
    mov edi, 0xAA1503EB; call a64_emit32    # mov x11, x21
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r13d; call a64_patch_b26
    WORD_PAIR 0xD280052C, 0x3800154C  # mov x12, #41 (')') ; strb w12, [x10], #1
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19_here

    # Test TRAP_REL_FLAG (bit 29 of x19): tbz x19, #29, debug_loc
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x36E80013; call a64_emit32    # tbz w19, #29, .
    mov qword ptr [rbp - 64], rbx
    # Release: " in function '<x22>' (defined at "
    mov edi, 11; mov esi, dword ptr [rbp - 36]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; call a64_bl_to
    mov edi, 0xAA1603EB; call a64_emit32    # mov x11, x22
    mov rbx, qword ptr [rip + g_code_len]; call a64_bl_to
    mov edi, 11; mov esi, dword ptr [rbp - 40]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; call a64_bl_to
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
    mov rbx, qword ptr [rip + g_code_len]; call a64_bl_to
    mov edi, dword ptr [rbp - 72]; call a64_patch_b26_here

    # Path: single-file uses rodata path, multi-file uses x23
    cmp qword ptr [rip + g_mod_count], 1
    ja 1f
    mov edi, 11; mov esi, dword ptr [rbp - 44]; call a64_emit_adr_rodata
    jmp 2f
1:  mov edi, 0xAA1703EB; call a64_emit32    # mov x11, x23
2:  mov rbx, qword ptr [rip + g_code_len]; call a64_bl_to

    # ':' + line ((x19 >> 12) & 0x1FFFF)
    WORD_PAIR 0xD280074C, 0x3800154C  # mov x12, #58 (':')
    mov edi, 0xD34C726B; call a64_emit32  # ubfx x11, x19, #12, #17
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r13d; call a64_patch_b26

    # If release -> ')' else ':' + col (x19 & 0xFFF)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x36E80013; call a64_emit32    # tbz w19, #29, debug_col
    mov qword ptr [rbp - 64], rbx
    WORD_PAIR 0xD280052C, 0x3800154C  # ')'
    call a64_emit_b_ph
    mov qword ptr [rbp - 72], rax

    mov edi, dword ptr [rbp - 64]
    mov rsi, qword ptr [rip + g_code_len]
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, esi; sub ecx, edi; sar ecx, 2; and ecx, 0x3FFF; shl ecx, 5
    or dword ptr [rax + rdi], ecx
    WORD_PAIR 0xD280074C, 0x3800154C  # ':'
    mov edi, 0x92402E6B; call a64_emit32  # and x11, x19, #0xFFF
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r13d; call a64_patch_b26
    mov edi, dword ptr [rbp - 72]; call a64_patch_b26_here

    # '\n', write(2, sp, x10 - sp), exit(101) (or UEFI ConOut write + EFI_ABORTED)
    WORD_PAIR 0xD280014C, 0x3800154C  # '\n'
    WORD_PAIR 0x910003E1, 0xCB010142  # mov x1, sp ; sub x2, x10, x1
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

# a64_emit_uefi_epilogue(): free UEFI string-arena overflow slabs (unless exited), restore AAPCS64 callee-saved regs, return
a64_emit_uefi_epilogue:
    push r12; push r13; push r14; push r15; push rbx
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (preserve EFI_STATUS)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000014; call a64_emit32    # adrp x20, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9401289; call a64_word_cbnz_x9  # ldr x9, [x20, #32] (UEFI_DATA_EXITED)
    mov r12, rax
    mov edi, 0xF9401A95; call a64_emit32    # ldr x21, [x20, #48] (UEFI_DATA_ARENA_HEAD)
    mov edi, 21; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xF9400689; call a64_word_cbz_x9   # ldr x9, [x20, #8] (SystemTable)
    mov r14, rax
    mov edi, 0xF9403136; call a64_emit32    # ldr x22, [x9, #0x60] (BootServices)
    mov edi, 22; call a64_emit_cbz_ph; mov r15, rax
    # Free live overflow slabs at [x21 + 16]
    WORD_PAIR 0xF9400AB7, 0xF9000ABF        # ldr x23, [x21, #16] ; str xzr, [x21, #16]
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 23; call a64_emit_cbz_ph; push rax
    WORDS
    .long 0xF85F82F8         # ldur x24, [x23, #-8] (prev slab)
    .long 0xD10042E0         # sub x0, x23, #16 (raw AllocatePool ptr)
    .long 0xF94026C8         # ldr x8, [x22, #0x48] (FreePool)
    .long 0xD63F0100         # blr x8
    .long 0xAA1803F7         # mov x23, x24
    WORDS_END
    call a64_emit_b_ph; mov edi, eax; mov esi, ebx; call a64_patch_b26
    pop rdi; call a64_patch_b19_here
    # Free any kept blocks at [x21 + 40]
    WORDS
    .long 0xF94016B7         # ldr x23, [x21, #40]
    .long 0xF90016BF         # str xzr, [x21, #40]
    .long 0xF9001ABF         # str xzr, [x21, #48]
    WORDS_END
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 23; call a64_emit_cbz_ph; push rax
    WORDS
    .long 0xF85F82F8         # ldur x24, [x23, #-8]
    .long 0xD10042E0         # sub x0, x23, #16
    .long 0xF94026C8         # ldr x8, [x22, #0x48] (FreePool)
    .long 0xD63F0100         # blr x8
    .long 0xAA1803F7         # mov x23, x24
    WORDS_END
    call a64_emit_b_ph; mov edi, eax; mov esi, ebx; call a64_patch_b26
    pop rdi; call a64_patch_b19_here
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    WORDS
    .long 0x6D493FEE         # ldp d14, d15, [sp, #144]
    .long 0x6D4837EC         # ldp d12, d13, [sp, #128]
    .long 0x6D472FEA         # ldp d10, d11, [sp, #112]
    .long 0x6D4627E8         # ldp d8,  d9,  [sp, #96]
    .long 0xA94573FB         # ldp x27, x28, [sp, #80]
    .long 0xA9446BF9         # ldp x25, x26, [sp, #64]
    .long 0xA94363F7         # ldp x23, x24, [sp, #48]
    .long 0xA9425BF5         # ldp x21, x22, [sp, #32]
    .long 0xA94153F3         # ldp x19, x20, [sp, #16]
    .long 0xA8CA7BFD         # ldp x29, x30, [sp], #160
    .long 0xD65F03C0         # ret
    WORDS_END
    # BootServices already exited: never return to dead firmware; shut down or halt cleanly.
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0xAA1403E8, 0xAA1303E1        # mov x8, x20 (&uefi_data) ; mov x1, x19 (ResetStatus)
    call a64_emit_uefi_post_exit_stop_x1
    pop rbx; pop r15; pop r14; pop r13; pop r12
    ret

# a64_emit_uefi_post_exit_stop(): expects x8 = UEFI data page; calls RuntimeServices->ResetSystem(Shutdown, EFI_ABORTED) or halts
a64_emit_uefi_post_exit_stop:
    mov edi, 1; mov rsi, 0x8000000000000015; call a64_mov_imm64  # x1 = EFI_ABORTED
# a64_emit_uefi_post_exit_stop_x1(): expects x8 = UEFI data page, x1 = ResetStatus
a64_emit_uefi_post_exit_stop_x1:
    push r12; push r13; push r14
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 9; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xF9402D2A; call a64_emit32    # ldr x10, [x9, #0x58] (RuntimeServices)
    mov edi, 10; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xF9403548; call a64_emit32    # ldr x8, [x10, #0x68] (ResetSystem)
    mov edi, 8; call a64_emit_cbz_ph; mov r14, rax
    WORDS
    .long 0xD2800040         # mov x0, #2 (EfiResetShutdown)
    .long 0xD2800002         # mov x2, #0
    .long 0xD2800003         # mov x3, #0
    .long 0xD63F0100         # blr x8
    WORDS_END
    mov edi, r12d; call a64_patch_b19_here
    mov edi, r13d; call a64_patch_b19_here
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0xD503207F, 0x17FFFFFF        # wfi ; b .-4
    pop r14; pop r13; pop r12
    ret

# a64_emit_stdout_write(): emit write-all(1, x1, x2), Windows WriteFile, or UEFI ConOut write (#172)
# Handles short writes, EINTR, EAGAIN (via poll/ppoll), and exits with code 1 on I/O error (/dev/full).
a64_emit_stdout_write:
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je 2f
    push r12; push r13; push r14
    mov edi, 2; call a64_emit_cbz_ph; mov r12, rax # cbz x2, done
    # Preserve buf/len in x10/x11 across svc (XNU/FreeBSD svc clobbers x0,x1)
    WORD_PAIR 0xAA0103EA, 0xAA0203EB        # mov x10, x1 ; mov x11, x2
    mov r13, qword ptr [rip + g_code_len]   # loop:
    WORD_PAIR 0xAA0A03E1, 0xAA0B03E2        # mov x1, x10 ; mov x2, x11
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1 (stdout)
    mov edi, 64; mov esi, 4; call a64_emit_syscall_checked
    mov edi, 0xF100001F; call a64_word_b_le # cmp x0, #0 ; b.le err
    mov r14, rax
    WORD_PAIR 0x8B00014A, 0xEB00016B        # add x10, x10, x0 ; subs x11, x11, x0
    call a64_b_hi                           # b.hi loop
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    call a64_emit_b_ph; push rax            # [done_ok]
    # err:
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xB100101F; call a64_word_b_eq # cmn x0, #4 (-EINTR)
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0xB1002C1F                     # cmn x0, #11 (Linux -EAGAIN)
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 3f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 4f
3:  mov edi, 0xB1008C1F                     # cmn x0, #35 (macOS/FreeBSD -EAGAIN)
4:  call a64_word_b_ne; mov r14, rax        # b.ne fatal
    # EAGAIN: save (x10, x11), poll(stdout, POLLOUT, -1), restore (x10, x11), retry
    WORDS
    .long 0xA9BE2FEA         # stp x10, x11, [sp, #-32]!
    .long 0x52800029         # mov w9, #1
    .long 0xB90013E9         # str w9, [sp, #16]
    .long 0x52800089         # mov w9, #4 (POLLOUT)
    .long 0xB90017E9         # str w9, [sp, #20]
    .long 0x910043E0         # add x0, sp, #16
    .long 0xD2800021         # mov x1, #1
    WORDS_END
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 5f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 6f
    WORDS
    .long 0xD2800002         # mov x2, #0
    .long 0xD2800003         # mov x3, #0
    .long 0xD2800104         # mov x4, #8
    WORDS_END
    mov edi, 73; xor esi, esi; call a64_emit_syscall
    jmp 7f
5:  mov edi, 0x92800002; call a64_emit32
    xor edi, edi; mov esi, 230; call a64_emit_syscall
    jmp 7f
6:  mov edi, 0x92800002; call a64_emit32
    xor edi, edi; mov esi, 209; call a64_emit_syscall
7:  mov edi, 0xA8C22FEA; call a64_emit32    # ldp x10, x11, [sp], #32
    mov edi, r13d; call a64_emit_b_to
    # fatal:
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, 94; mov esi, 1; call a64_emit_syscall # exit_group(1) / exit(1)
    # done:
    pop rdi; call a64_patch_b26_here        # [done_ok]
    mov edi, r12d; call a64_patch_b19_here
    pop r14; pop r13; pop r12
    ret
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
1:  push rbx; push r12
    mov edi, HELPER_UEFI_WRITE
    mov esi, HBIT_UEFI_WRITE
    call a64_emit_bl_helper                 # bl __rt_uefi_write(x1=ptr, x2=len)
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9401109; call a64_emit32    # ldr x9, [x8, #32] (UEFI_DATA_EXITED)
    mov edi, 9; call a64_emit_cbz_ph; mov r12, rax
    call a64_emit_uefi_post_exit_stop       # boot services exited: power off/halt cleanly
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0xF9400D09, 0x9100013F  # ldr x9, [x8, #24] (UEFI_DATA_RSP) ; mov sp, x9
    xor edi, edi
    mov rsi, 0x8000000000000015             # EFI_ABORTED
    call a64_mov_imm64
    pop r12; pop rbx
    jmp a64_emit_uefi_epilogue

# a64_emit_uefi_write_helper(): emits __rt_uefi_write(x1=utf8_ptr, x2=byte_len)
# Converts UTF-8 (1/2/3-byte) to UTF-16LE CHAR16[128] chunks on stack, expanding bare '\n' to '\r\n',
# replacing 4-byte UTF-8 (> U+FFFF) with '?' (#824: UEFI console takes 16-bit CHAR16),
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

    WORD_PAIR 0xA9BD7BFD, 0xA90153F3  # stp x29, x30, [sp, #-48]! ; stp x19, x20, [sp, #16]
    WORD_PAIR 0xA9025BF5, 0xD10403FF  # stp x21, x22, [sp, #32] ; sub sp, sp, #256 (CHAR16[128])

    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9400913; call a64_emit32    # ldr x19, [x8, #16] (UEFI_DATA_CONOUT)
    mov edi, 19; call a64_emit_cbz_ph       # cbz x19, .Ldone
    mov qword ptr [rbp - 8], rax
    WORD_PAIR 0xAA0103F4, 0x8B020035  # mov x20, x1 (cur) ; add x21, x1, x2 (end)
    mov edi, 0xD2800016; call a64_emit32  # mov x22, #0 (prev byte)

    # .Lchunk (r12):
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xEB15029F; call a64_word_b_hs    # cmp x20, x21 ; b.hs .Ldone
    mov qword ptr [rbp - 16], rax
    WORD_PAIR 0x910003E9, 0x9103E3EA  # mov x9, sp (dst) ; add x10, sp, #248 (limit: room for \r\n + NUL)

    # .Lfill (r13):
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB15029F; call a64_word_b_hs    # cmp x20, x21 ; b.hs .Lflush
    mov qword ptr [rbp - 24], rax
    mov edi, 0xEB0A013F; call a64_word_b_hs    # cmp x9, x10 ; b.hs .Lflush
    mov qword ptr [rbp - 32], rax
    WORD_PAIR 0x3840168B, 0x7100297F  # ldrb w11, [x20], #1 ; cmp w11, #10 ('\n')
    call a64_b_ne      # b.ne .Lnot_nl
    mov r14, rax
    mov edi, 0x710036DF; call a64_word_b_eq    # cmp w22, #13 ('\r') ; b.eq .Lemit_lf
    mov r15, rax
    WORD_PAIR 0x528001AC, 0x7800252C  # mov w12, #13 ; strh w12, [x9], #2
    # .Lemit_lf:
    mov edi, r15d; call a64_patch_b19_here
    WORD_PAIR 0x5280014C, 0x7800252C  # mov w12, #10 ; strh w12, [x9], #2
    mov edi, 0xD2800156; call a64_word_b_to_r13  # mov x22, #10

    # .Lnot_nl:
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xAA0B03F6; call a64_emit32    # mov x22, x11
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 40], rax           # tbz w11, #7, .Lstore
    mov edi, 0x3638000B; call a64_emit32

    # 2-byte UTF-8: 110xxxxx 10xxxxxx
    WORD_PAIR 0x121B096C, 0x7103019F  # and w12, w11, #0xE0 ; cmp w12, #0xC0
    call a64_b_ne      # b.ne .Lchk_utf3
    mov r14, rax
    mov edi, 0xEB15029F; call a64_word_b_hs    # cmp x20, x21 ; b.hs .Lqmark
    mov qword ptr [rbp - 64], rax
    WORDS
    .long 0x1200116B         # and w11, w11, #0x1F
    .long 0x531A656B         # lsl w11, w11, #6
    .long 0x3840168C         # ldrb w12, [x20], #1
    .long 0x1200158C         # and w12, w12, #0x3F
    .long 0x2A0C016B         # orr w11, w11, w12
    WORDS_END
    call a64_emit_b_ph                      # b .Lstore
    mov qword ptr [rbp - 48], rax

    # .Lchk_utf3: 3-byte UTF-8: 1110xxxx 10xxxxxx 10xxxxxx
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0x121C0D6C, 0x7103819F  # and w12, w11, #0xF0 ; cmp w12, #0xE0
    call a64_b_ne      # b.ne .Lchk_utf4
    mov r14, rax
    WORD_PAIR 0x9100068D, 0xEB1501BF  # add x13, x20, #1 ; cmp x13, x21
    call a64_b_hs      # b.hs .Lqmark
    mov qword ptr [rbp - 72], rax
    WORDS
    .long 0x12000D6B         # and w11, w11, #0x0F
    .long 0x53144D6B         # lsl w11, w11, #12
    .long 0x3840168C         # ldrb w12, [x20], #1
    .long 0x1200158C         # and w12, w12, #0x3F
    .long 0x2A0C196B         # orr w11, w11, w12, lsl #6
    .long 0x3840168C         # ldrb w12, [x20], #1
    .long 0x1200158C         # and w12, w12, #0x3F
    .long 0x2A0C016B         # orr w11, w11, w12
    WORDS_END
    call a64_emit_b_ph                      # b .Lstore
    mov qword ptr [rbp - 56], rax

    # .Lchk_utf4: skip 3 continuation bytes of 4-byte UTF-8 and emit '?'
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0x121D116C, 0x7103C19F  # and w12, w11, #0xF8 ; cmp w12, #0xF0
    call a64_b_ne      # b.ne .Lqmark
    mov qword ptr [rbp - 80], rax
    WORD_PAIR 0x91000E8D, 0xEB1501BF  # add x13, x20, #3 ; cmp x13, x21
    call a64_b_hi      # b.hi .Lqmark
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
    mov edi, 0x7800252B; call a64_word_b_to_r13    # strh w11, [x9], #2

    # .Lflush:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    WORDS
    .long 0x7900013F         # strh wzr, [x9] (NUL terminator)
    .long 0xAA1303E0         # mov x0, x19 (This = ConOut)
    .long 0x910003E1         # mov x1, sp  (String = buf)
    .long 0xF9400668         # ldr x8, [x19, #8] (ConOut->OutputString)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_emit_b_ph
    call a64_patch_b26_r12

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    WORDS
    .long 0x910403FF         # add sp, sp, #256
    .long 0xA9425BF5         # ldp x21, x22, [sp, #32]
    .long 0xA94153F3         # ldp x19, x20, [sp, #16]
    .long 0xA8C37BFD         # ldp x29, x30, [sp], #48
    .long 0xD65F03C0         # ret
    WORDS_END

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
    sub rsp, 32
    push rbx
    push r12

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_VENDOR * 8], rax

    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    WORD_PAIR 0x91010100, 0x3900001F  # add x0, x8, #64 (UEFI_DATA_VENDOR) ; strb wzr, [x0]
    mov edi, 0xF9400509; call a64_word_cbz_x9  # ldr x9, [x8, #8] (UEFI_DATA_SYSTAB) ; cbz x9, .Ldone
    mov qword ptr [rbp - 8], rax
    mov edi, 0xF9400D29; call a64_word_cbz_x9  # ldr x9, [x9, #24] (FirmwareVendor) ; cbz x9, .Ldone
    mov qword ptr [rbp - 16], rax
    WORDS
    .long 0xAA0003ED         # mov x13, x0 (dst)
    .long 0x9101FC0E         # add x14, x0, #127 (limit = dst_end - 1)
    .long 0xD280100F         # mov x15, #128 (max CHAR16 units)
    WORDS_END
    call a64_emit_uefi_utf16_to_utf8

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    call a64_ret    # ret

    pop r12
    pop rbx
    leave
    ret
# a64_emit_uefi_mem_helper(): emits __rt_uefi_mem_bytes() -> x0 = total RAM in bytes known to the firmware
# via GetMemoryMap (includes runtime services code/data and ACPI NVS memory)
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

    WORD_PAIR 0xA9BD7BFD, 0xA90153F3  # stp x29, x30, [sp, #-48]! ; stp x19, x20, [sp, #16]
    WORD_PAIR 0xA9025BF5, 0xD10103FF  # stp x21, x22, [sp, #32] ; sub sp, sp, #64 ([0]=mapSz,[8]=key,[16]=descSz,[24]=ver,[32]=buf)

    mov edi, 0xD2800015; call a64_emit32    # mov x21, #0 (totalPages)
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9400509; call a64_word_cbz_x9    # ldr x9, [x8, #8] (SystemTable) ; cbz x9, .Ldone
    mov qword ptr [rbp - 8], rax
    mov edi, 0xF9403133; call a64_emit32    # ldr x19, [x9, #0x60] (BootServices)
    mov edi, 19; call a64_emit_cbz_ph       # cbz x19, .Ldone
    mov qword ptr [rbp - 16], rax

    # 1. Probe GetMemoryMap(&mapSize=0, NULL, &mapKey, &descSize, &descVer)
    WORDS
    .long 0xF90003FF         # str xzr, [sp, #0]
    .long 0xF9000BFF         # str xzr, [sp, #16]
    .long 0xF90013FF         # str xzr, [sp, #32]
    .long 0x910003E0         # mov x0, sp
    .long 0xD2800001         # mov x1, #0
    .long 0x910023E2         # add x2, sp, #8
    .long 0x910043E3         # add x3, sp, #16
    .long 0x910063E4         # add x4, sp, #24
    .long 0xF9401E68         # ldr x8, [x19, #0x38]
    .long 0xD63F0100         # blr x8
    WORDS_END

    # 2. Add 4096 headroom and AllocatePool(EfiLoaderData=2, mapSize, &buf)
    mov edi, 0xF94003E1; call a64_emit32    # ldr x1, [sp, #0]
    mov edi, 1; call a64_emit_cbz_ph        # cbz x1, .Ldone
    mov qword ptr [rbp - 24], rax
    WORDS
    .long 0x91400421         # add x1, x1, #4096
    .long 0xF90003E1         # str x1, [sp, #0]
    .long 0xD2800040         # mov x0, #2
    .long 0x910083E2         # add x2, sp, #32
    .long 0xF9402268         # ldr x8, [x19, #0x40] (AllocatePool)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0     # cbnz x0, .Ldone
    mov qword ptr [rbp - 32], rax
    mov edi, 0xF94013F4; call a64_emit32    # ldr x20, [sp, #32] (buf)
    mov edi, 20; call a64_emit_cbz_ph       # cbz x20, .Ldone
    mov qword ptr [rbp - 40], rax

    # 3. Real GetMemoryMap(&mapSize, buf, &mapKey, &descSize, &descVer)
    WORDS
    .long 0x910003E0         # mov x0, sp
    .long 0xAA1403E1         # mov x1, x20
    .long 0x910023E2         # add x2, sp, #8
    .long 0x910043E3         # add x3, sp, #16
    .long 0x910063E4         # add x4, sp, #24
    .long 0xF9401E68         # ldr x8, [x19, #0x38]
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0     # cbnz x0, .Lfree
    mov qword ptr [rbp - 48], rax

    # 4. Sum RAM pages across types 1..7, 9..10
    WORD_PAIR 0xF94003EA, 0xF9400BEB  # ldr x10, [sp, #0] (mapSize) ; ldr x11, [sp, #16] (descSize)
    mov edi, 11; call a64_emit_cbz_ph       # cbz x11, .Lfree
    mov qword ptr [rbp - 56], rax
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0 (off)

    # .Lloop (r12):
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xEB0A013F; call a64_word_b_hs    # cmp x9, x10 ; b.hs .Lfree
    mov qword ptr [rbp - 64], rax
    WORD_PAIR 0xB8696A8C, 0x7100059F  # ldr w12, [x20, x9] (Type) ; cmp w12, #1
    call a64_b_lo      # b.lo .Lnext
    mov r13, rax
    mov edi, 0x7100299F; call a64_word_b_hi    # cmp w12, #10 ; b.hi .Lnext
    mov r14, rax
    mov edi, 0x7100219F; call a64_word_b_eq    # cmp w12, #8 ; b.eq .Lnext
    mov r15, rax
    WORD_PAIR 0x8B09028D, 0xF9400DAE  # add x13, x20, x9 ; ldr x14, [x13, #24] (NumberOfPages)
    mov edi, 0x8B0E02B5; call a64_emit32  # add x21, x21, x14

    # .Lnext:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0x8B0B0129; call a64_word_b    # add x9, x9, x11
    call a64_patch_b26_r12

    # .Lfree:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    WORD_PAIR 0xAA1403E0, 0xF9402668  # mov x0, x20 (buf) ; ldr x8, [x19, #0x48] (FreePool)
    call a64_blr_x8  # blr x8

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    WORDS
    .long 0xD374CEA0         # lsl x0, x21, #12 (pages * 4096)
    .long 0x910103FF         # add sp, sp, #64
    .long 0xA9425BF5         # ldp x21, x22, [sp, #32]
    .long 0xA94153F3         # ldp x19, x20, [sp, #16]
    .long 0xA8C37BFD         # ldp x29, x30, [sp], #48
    .long 0xD65F03C0         # ret
    WORDS_END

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

    WORD_PAIR 0xA9BF7BFD, 0xD10083FF  # stp x29, x30, [sp, #-16]! ; sub sp, sp, #32 ([0]=cols,[8]=rows,[16]=op)
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9400909; call a64_word_cbz_x9    # ldr x9, [x8, #16] (ConOut) ; cbz x9, .Lzero
    mov qword ptr [rbp - 8], rax
    WORD_PAIR 0xAA0003EA, 0xAA0903E0  # mov x10, x0 (op) ; mov x0, x9  (This = ConOut)

    # op == 0: ClearScreen
    mov edi, 0xF100015F; call a64_word_b_ne    # cmp x10, #0 ; b.ne .Lop1
    mov r14, rax
    WORD_PAIR 0xF9401928, 0xD63F0100  # ldr x8, [x9, #0x30] ; blr x8
    call a64_emit_b_ph
    mov qword ptr [rbp - 16], rax

    # op == 1: SetAttribute
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xF100055F; call a64_word_b_ne    # cmp x10, #1 ; b.ne .Lop2
    mov r14, rax
    WORDS
    .long 0x92400C21         # and x1, x1, #15
    .long 0x92400842         # and x2, x2, #7
    .long 0xAA021021         # orr x1, x1, x2, lsl #4
    .long 0xF9401528         # ldr x8, [x9, #0x28]
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_emit_b_ph
    mov qword ptr [rbp - 24], rax

    # op == 2: SetCursorPosition
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xF100095F; call a64_word_b_ne    # cmp x10, #2 ; b.ne .Lop3
    mov r14, rax
    WORD_PAIR 0xF9401D28, 0xD63F0100  # ldr x8, [x9, #0x38] ; blr x8
    call a64_emit_b_ph
    mov qword ptr [rbp - 32], rax

    # op == 3: EnableCursor
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xF1000D5F; call a64_word_b_ne    # cmp x10, #3 ; b.ne .Lop45
    mov r14, rax
    WORD_PAIR 0xF100003F, 0x9A9F07E1  # cmp x1, #0 ; cset x1, ne
    WORD_PAIR 0xF9402128, 0xD63F0100  # ldr x8, [x9, #0x40] ; blr x8
    call a64_emit_b_ph
    mov qword ptr [rbp - 40], rax

    # op == 4 (consoleCols) / op == 5 (consoleRows): ConOut->QueryMode
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0xF9000BEA, 0xF940252B  # str x10, [sp, #16] (save op) ; ldr x11, [x9, #0x48] (ConOut->Mode)
    mov edi, 11; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax
    WORDS
    .long 0xB9800561         # ldrsw x1, [x11, #4] (Mode->Mode)
    .long 0xF90003FF         # str xzr, [sp, #0]
    .long 0xF90007FF         # str xzr, [sp, #8]
    .long 0x910003E2         # mov x2, sp (&cols)
    .long 0x910023E3         # add x3, sp, #8 (&rows)
    .long 0xF9400D28         # ldr x8, [x9, #0x18] (QueryMode)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 56], rax
    WORD_PAIR 0xF9400BEA, 0xF94003E0  # ldr x10, [sp, #16] ; ldr x0, [sp, #0] (cols)
    mov edi, 0xF100155F; call a64_word_b_ne  # cmp x10, #5
    mov qword ptr [rbp - 64], rax
    mov edi, 0xF94007E0; call a64_word_b    # ldr x0, [sp, #8] (rows)
    mov qword ptr [rbp - 72], rax

    # .Lzero:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    call a64_zero_x0    # mov x0, #0

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 16]; call a64_patch_b26
    mov edi, dword ptr [rbp - 24]; call a64_patch_b26
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, dword ptr [rbp - 40]; call a64_patch_b26
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, dword ptr [rbp - 72]; call a64_patch_b26
    WORD_PAIR 0x910083FF, 0xA8C17BFD  # add sp, sp, #32 ; ldp x29, x30, [sp], #16
    call a64_ret  # ret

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
    sub rsp, 96
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_KEY * 8], rax

    WORD_PAIR 0xA9BD7BFD, 0xA90153F3  # stp x29, x30, [sp, #-48]! ; stp x19, x20, [sp, #16]
    WORD_PAIR 0xA9025BF5, 0xD10083FF  # stp x21, x22, [sp, #32] ; sub sp, sp, #32 ([0]=key, [8]=ev, [16]=idx)

    mov edi, 0xAA0003F5; call a64_emit32    # mov x21, x0 (blocking)
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9400509; call a64_word_cbz_x9    # ldr x9, [x8, #8] (SystemTable) ; cbz x9, .Lnone
    mov qword ptr [rbp - 8], rax
    mov edi, 0xF9401933; call a64_emit32    # ldr x19, [x9, #0x30] (ConIn)
    mov edi, 19; call a64_emit_cbz_ph       # cbz x19, .Lnone
    mov qword ptr [rbp - 16], rax
    mov edi, 0xF9403134; call a64_emit32    # ldr x20, [x9, #0x60] (BootServices)

    # .Lretry (r12):
    mov r12, qword ptr [rip + g_code_len]
    WORDS
    .long 0xF90003FF         # str xzr, [sp]
    .long 0xAA1303E0         # mov x0, x19
    .long 0x910003E1         # mov x1, sp
    .long 0xF9400668         # ldr x8, [x19, #8] (ReadKeyStroke)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbz_x0      # cbz x0, .Lgot
    mov qword ptr [rbp - 40], rax
    call a64_cbz_x21       # cbz x21, .Lnone
    mov qword ptr [rbp - 24], rax
    # Only wait if status == EFI_NOT_READY (0x8000000000000006); any other error returns -1
    mov edi, 9; mov rsi, 0x8000000000000006; call a64_mov_imm64
    mov edi, 0xEB09001F; call a64_word_b_ne # cmp x0, x9 ; b.ne .Lnone
    mov qword ptr [rbp - 64], rax
    mov edi, 20; call a64_emit_cbz_ph       # cbz x20, .Lnone
    mov qword ptr [rbp - 32], rax
    mov edi, 0xF9400A69; call a64_word_cbz_x9 # ldr x9, [x19, #16] (WaitForKey) ; cbz x9, .Lnone
    mov qword ptr [rbp - 72], rax
    WORDS
    .long 0xF90007E9         # str x9, [sp, #8]
    .long 0xD2800020         # mov x0, #1
    .long 0x910023E1         # add x1, sp, #8
    .long 0x910043E2         # add x2, sp, #16
    .long 0xF9403288         # ldr x8, [x20, #0x60] (WaitForEvent)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0                        # WaitForEvent failed -> .Lnone
    mov qword ptr [rbp - 80], rax
    call a64_emit_b_ph
    call a64_patch_b26_r12

    # .Lgot:
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19_here
    mov edi, 0x794007E0; call a64_emit32    # ldrh w0, [sp, #2] (UnicodeChar)
    call a64_cbnz_x0     # cbnz x0, .Ldone
    mov qword ptr [rbp - 48], rax
    WORD_PAIR 0x794003E0, 0xB2700000  # ldrh w0, [sp, #0] (ScanCode) ; orr x0, x0, #0x10000
    call a64_emit_b_ph
    mov qword ptr [rbp - 56], rax

    # .Lnone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, dword ptr [rbp - 72]; call a64_patch_b19
    mov edi, dword ptr [rbp - 80]; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b26
    WORDS
    .long 0x910083FF         # add sp, sp, #32
    .long 0xA9425BF5         # ldp x21, x22, [sp, #32]
    .long 0xA94153F3         # ldp x19, x20, [sp, #16]
    .long 0xA8C37BFD         # ldp x29, x30, [sp], #48
    .long 0xD65F03C0         # ret
    WORDS_END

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

    mov edi, 0xF100001F; call a64_word_b_le    # cmp x0, #0 ; b.le .Lret
    mov r12, rax
    WORD_PAIR 0xA9BF7BFD, 0xD2807D09  # stp x29, x30, [sp, #-16]! ; mov x9, #1000
    mov edi, 0x9B097C00; call a64_emit32  # mul x0, x0, x9
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9400509; call a64_word_cbz_x9    # ldr x9, [x8, #8] (SystemTable) ; cbz x9, .Ldone
    mov r13, rax
    mov edi, 0xF940312A; call a64_word_cbz_x10    # ldr x10, [x9, #0x60] (BootServices) ; cbz x10, .Ldone
    mov r14, rax
    WORD_PAIR 0xF9407D48, 0xD63F0100  # ldr x8, [x10, #0xF8] (Stall) ; blr x8
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    mov edi, r12d; call a64_patch_b19_here
    call a64_ret    # ret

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
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9400509; call a64_word_cbz_x9    # ldr x9, [x8, #8] (SystemTable) ; cbz x9, .Ldone
    mov r12, rax
    mov edi, 0xF9402D2A; call a64_word_cbz_x10    # ldr x10, [x9, #0x58] (RuntimeServices) ; cbz x10, .Ldone
    mov r13, rax
    WORDS
    .long 0xD2800001         # mov x1, #0
    .long 0xD2800002         # mov x2, #0
    .long 0xD2800003         # mov x3, #0
    .long 0xF9403548         # ldr x8, [x10, #0x68] (ResetSystem)
    .long 0xD63F0100         # blr x8
    WORDS_END
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, r13d; call a64_patch_b19
    WORD_PAIR 0xA8C17BFD, 0xD65F03C0  # ldp x29, x30, [sp], #16 ; ret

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

# a64_emit_uefi_try_alloc_helper(): __rt_uefi_try_alloc(x0=size) -> x0=ptr | 0 (fallible UEFI string-arena alloc)
a64_emit_uefi_try_alloc_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 64
    push rbx; push r12; push r13; push r14; push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_TRY_ALLOC * 8], rax

    WORDS
    .long 0x91001C00         # add x0, x0, #7
    .long 0x927DF000         # and x0, x0, #-8
    .long 0xF100001F         # cmp x0, #0
    WORDS_END
    call a64_b_le; mov r12, rax             # b.le .Lret0_fast
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8                        # adrp x8, bss_page
    mov edi, ebx; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    mov edi, 0x91404108; call a64_emit32    # add x8, x8, #0x10000
    mov edi, 0xA9402909; call a64_word_cbnz_x9  # ldp x9, x10, [x8] (cursor, rem)
    mov r13, rax
    mov edi, 0x91010109; call a64_emit32    # add x9, x8, #64
    mov edi, 10; mov esi, 0x50000 - 64; call a64_mov_imm64
    mov edi, r13d; call a64_patch_b19_here
    mov edi, 0xEB00015F; call a64_word_b_lo # cmp x10, x0
    mov r13, rax                            # b.lo .Lrefill
    WORDS
    .long 0xCB00014A         # sub x10, x10, x0
    .long 0x8B00012B         # add x11, x9, x0
    .long 0xA900290B         # stp x11, x10, [x8]
    .long 0xAA0903E0         # mov x0, x9
    .long 0xD65F03C0         # ret
    WORDS_END
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0xD2800000, 0xD65F03C0        # mov x0, #0 ; ret

    # .Lrefill: fallible BootServices->AllocatePool, links into [x20+16] and UEFI_DATA_ARENA_HEAD
    mov edi, r13d; call a64_patch_b19_here
    WORDS
    .long 0xA9BD7BFD         # stp x29, x30, [sp, #-48]!
    .long 0xA90153F3         # stp x19, x20, [sp, #16]
    .long 0xA9025BF5         # stp x21, x22, [sp, #32]
    .long 0xD10043FF         # sub sp, sp, #16
    .long 0xAA0003F3         # mov x19, x0 (size)
    .long 0xAA0803F4         # mov x20, x8 (&arena_hdr)
    WORDS_END
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8                        # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9401109; call a64_word_cbnz_x9  # ldr x9, [x8, #32] (UEFI_DATA_EXITED)
    mov qword ptr [rbp - 8], rax
    mov edi, 0xF9400509; call a64_word_cbz_x9   # ldr x9, [x8, #8] (SystemTable)
    mov qword ptr [rbp - 16], rax
    mov edi, 0xF9403136; call a64_emit32    # ldr x22, [x9, #0x60] (BootServices)
    mov edi, 22; call a64_emit_cbz_ph; mov qword ptr [rbp - 24], rax
    mov edi, 0xF9001914; call a64_emit32    # str x20, [x8, #48] (UEFI_DATA_ARENA_HEAD)
    mov edi, 0xB1004275; call a64_word_b_hs # adds x21, x19, #16 ; b.cs .Lfail
    mov qword ptr [rbp - 32], rax
    WORDS
    .long 0xD2A00029         # mov x9, #65536
    .long 0xEB0902BF         # cmp x21, x9
    .long 0x9A8982B5         # csel x21, x21, x9, hi
    .long 0xF90003FF         # str xzr, [sp]
    .long 0xD2800040         # mov x0, #2 (EfiLoaderData)
    .long 0xAA1503E1         # mov x1, x21
    .long 0x910003E2         # mov x2, sp
    .long 0xF94022C8         # ldr x8, [x22, #0x40] (AllocatePool)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 40], rax
    mov edi, 0xF94003E9; call a64_word_cbz_x9   # ldr x9, [sp] (new_raw)
    mov qword ptr [rbp - 48], rax
    WORDS
    .long 0xF9000135         # str x21, [x9, #0] (mapped_bytes)
    .long 0xF9400A8A         # ldr x10, [x20, #16] (prev slab)
    .long 0xF900052A         # str x10, [x9, #8]
    .long 0x91004120         # add x0, x9, #16 (slab / returned ptr)
    .long 0xF9000A80         # str x0, [x20, #16]
    .long 0x8B13000A         # add x10, x0, x19 (new cursor)
    .long 0xD10042AB         # sub x11, x21, #16
    .long 0xCB13016B         # sub x11, x11, x19 (new rem)
    .long 0xA9002E8A         # stp x10, x11, [x20]
    WORDS_END
    call a64_emit_b_ph; mov r12, rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    call a64_zero_x0
    mov edi, r12d; call a64_patch_b26_here
    WORDS
    .long 0x910043FF         # add sp, sp, #16
    .long 0xA9425BF5         # ldp x21, x22, [sp, #32]
    .long 0xA94153F3         # ldp x19, x20, [sp, #16]
    .long 0xA8C37BFD         # ldp x29, x30, [sp], #48
    .long 0xD65F03C0         # ret
    WORDS_END
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_emit_uefi_utf8_to_utf16(edi=slash_map): single shared UTF-8 -> UTF-16LE loop (#802, #173).
# Runtime inputs: x11=src (NUL-term UTF-8), x9=dst (CHAR16*), x10=limit (dst_end - 2).
# Runtime exit: NUL written at [x9], x9 points at NUL. Preserves x10, x19..x28. Clobbers x11..x15.
a64_emit_uefi_utf8_to_utf16:
    push rbp
    mov rbp, rsp
    sub rsp, 96
    push rbx; push r12; push r13; push r14; push r15
    mov dword ptr [rbp - 4], edi            # slash_map

    mov rbx, qword ptr [rip + g_code_len]   # .Llp:
    mov edi, 0x3840156C; call a64_word_cbz_x12  # ldrb w12, [x11], #1 ; cbz x12, .Ldone
    mov qword ptr [rbp - 16], rax
    mov edi, 0xEB0A013F; call a64_word_b_hs # cmp x9, x10 ; b.hs .Ldone
    mov qword ptr [rbp - 24], rax
    mov edi, 0x7219019F; call a64_word_b_ne # tst w12, #0x80 ; b.ne .Lmb
    mov r12, rax
    cmp dword ptr [rbp - 4], 0
    je 1f
    mov edi, 0x7100BD9F; call a64_word_b_ne # cmp w12, #47 ('/')
    mov r13, rax
    mov edi, 0x52800B8C; call a64_emit32    # mov w12, #92 ('\')
    mov edi, r13d; call a64_patch_b19_here
1:  mov edi, 0x7800252C; call a64_emit32    # strh w12, [x9], #2
    call a64_emit_b_ph; mov edi, eax; mov esi, ebx; call a64_patch_b26

    # .Lmb: 2-byte UTF-8
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0x121B098D, 0x710301BF        # and w13, w12, #0xE0 ; cmp w13, #0xC0
    call a64_b_ne; mov r12, rax             # b.ne .Lchk3
    WORDS
    .long 0x3940016D         # ldrb w13, [x11]
    .long 0x521901AD         # eor w13, w13, #0x80
    .long 0x721A05BF         # tst w13, #0xC0
    WORDS_END
    call a64_b_ne; mov qword ptr [rbp - 32], rax    # b.ne .Lrep
    WORDS
    .long 0x9100056B         # add x11, x11, #1
    .long 0x1200118C         # and w12, w12, #0x1F
    .long 0x2A0C19AC         # orr w12, w13, w12, lsl #6
    .long 0x7800252C         # strh w12, [x9], #2
    WORDS_END
    call a64_emit_b_ph; mov edi, eax; mov esi, ebx; call a64_patch_b26

    # .Lchk3: 3-byte UTF-8
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0x121C0D8D, 0x710381BF        # and w13, w12, #0xF0 ; cmp w13, #0xE0
    call a64_b_ne; mov r12, rax             # b.ne .Lchk4
    WORDS
    .long 0x3940016D         # ldrb w13, [x11]
    .long 0x521901AD         # eor w13, w13, #0x80
    .long 0x721A05BF         # tst w13, #0xC0
    WORDS_END
    call a64_b_ne; mov qword ptr [rbp - 40], rax
    WORDS
    .long 0x3940056E         # ldrb w14, [x11, #1]
    .long 0x521901CE         # eor w14, w14, #0x80
    .long 0x721A05DF         # tst w14, #0xC0
    WORDS_END
    call a64_b_ne; mov qword ptr [rbp - 48], rax
    WORDS
    .long 0x9100096B         # add x11, x11, #2
    .long 0x12000D8C         # and w12, w12, #0x0F
    .long 0x53144D8C         # lsl w12, w12, #12
    .long 0x2A0D198C         # orr w12, w12, w13, lsl #6
    .long 0x2A0E018C         # orr w12, w12, w14
    .long 0x7800252C         # strh w12, [x9], #2
    WORDS_END
    call a64_emit_b_ph; mov edi, eax; mov esi, ebx; call a64_patch_b26

    # .Lchk4: 4-byte UTF-8 -> UTF-16 surrogate pair
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0x121D118D, 0x7103C1BF        # and w13, w12, #0xF8 ; cmp w13, #0xF0
    call a64_b_ne; mov qword ptr [rbp - 56], rax
    WORDS
    .long 0x3940016D         # ldrb w13, [x11]
    .long 0x521901AD         # eor w13, w13, #0x80
    .long 0x721A05BF         # tst w13, #0xC0
    WORDS_END
    call a64_b_ne; mov qword ptr [rbp - 64], rax
    WORDS
    .long 0x3940056E         # ldrb w14, [x11, #1]
    .long 0x521901CE         # eor w14, w14, #0x80
    .long 0x721A05DF         # tst w14, #0xC0
    WORDS_END
    call a64_b_ne; mov qword ptr [rbp - 72], rax
    WORDS
    .long 0x3940096F         # ldrb w15, [x11, #2]
    .long 0x521901EF         # eor w15, w15, #0x80
    .long 0x721A05FF         # tst w15, #0xC0
    WORDS_END
    call a64_b_ne; mov qword ptr [rbp - 80], rax
    WORDS
    .long 0x91000D6B         # add x11, x11, #3
    .long 0x1200098C         # and w12, w12, #0x07
    .long 0x530E358C         # lsl w12, w12, #18
    .long 0x2A0D318C         # orr w12, w12, w13, lsl #12
    .long 0x2A0E198C         # orr w12, w12, w14, lsl #6
    .long 0x2A0F018C         # orr w12, w12, w15
    .long 0x5140418C         # sub w12, w12, #0x10000
    .long 0x7144019F         # cmp w12, #0x100000
    WORDS_END
    call a64_b_hs; mov qword ptr [rbp - 88], rax    # b.hs .Lrep (checks <0x10000 and >0x10FFFF)
    WORD_PAIR 0x9100092D, 0xEB0A01BF        # add x13, x9, #2 ; cmp x13, x10
    call a64_b_hs; mov qword ptr [rbp - 96], rax    # b.hs .Ldone (need 2 CHAR16 units + NUL)
    WORDS
    .long 0x530A7D8D         # lsr w13, w12, #10
    .long 0x529B000E         # mov w14, #0xD800
    .long 0x2A0E01AD         # orr w13, w13, w14
    .long 0x7800252D         # strh w13, [x9], #2
    .long 0x1200258C         # and w12, w12, #0x3FF
    .long 0x529B800E         # mov w14, #0xDC00
    .long 0x2A0E018C         # orr w12, w12, w14
    .long 0x7800252C         # strh w12, [x9], #2
    WORDS_END
    call a64_emit_b_ph; mov edi, eax; mov esi, ebx; call a64_patch_b26

    # .Lrep: invalid UTF-8 -> U+FFFD
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, dword ptr [rbp - 72]; call a64_patch_b19
    mov edi, dword ptr [rbp - 80]; call a64_patch_b19
    mov edi, dword ptr [rbp - 88]; call a64_patch_b19
    WORD_PAIR 0x529FFFAC, 0x7800252C        # mov w12, #0xFFFD ; strh w12, [x9], #2
    call a64_emit_b_ph; mov edi, eax; mov esi, ebx; call a64_patch_b26

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 96]; call a64_patch_b19
    mov edi, 0x7900013F; call a64_emit32    # strh wzr, [x9]

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_emit_uefi_utf16_to_utf8(): single shared UTF-16LE -> UTF-8 loop with surrogate pairs (#173, #642).
# Runtime inputs: x9=CHAR16 src, x15=max units, x13=UTF-8 dst, x14=limit (dst_end - 1).
# Runtime exit: NUL written at [x13], x13 points at NUL. Preserves x14, x19..x28. Clobbers x8..x13, x15.
a64_emit_uefi_utf16_to_utf8:
    push rbp
    mov rbp, rsp
    sub rsp, 64
    push rbx; push r12; push r13; push r14; push r15

    mov rbx, qword ptr [rip + g_code_len]   # .Llp:
    mov edi, 15; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax     # cbz x15, .Ldone
    mov edi, 0x7840252A; call a64_word_cbz_x10  # ldrh w10, [x9], #2 ; cbz x10, .Ldone
    mov qword ptr [rbp - 16], rax
    WORD_PAIR 0xD10005EF, 0x7102015F        # sub x15, x15, #1 ; cmp w10, #0x80
    call a64_b_hs; mov r12, rax             # b.hs .Lmb
    mov edi, 0xEB0E01BF; call a64_word_b_hs # cmp x13, x14 ; b.hs .Ldone
    mov qword ptr [rbp - 24], rax
    mov edi, 0x380015AA; call a64_emit32    # strb w10, [x13], #1
    call a64_emit_b_ph; mov edi, eax; mov esi, ebx; call a64_patch_b26

    # .Lmb: 2-byte UTF-8 (< 0x800)
    mov edi, r12d; call a64_patch_b19_here
    mov edi, 0x7120015F; call a64_word_b_hs # cmp w10, #0x800 ; b.hs .Lchk34
    mov r12, rax
    WORD_PAIR 0x910009AB, 0xEB0E017F        # add x11, x13, #2 ; cmp x11, x14
    call a64_b_hi; mov qword ptr [rbp - 32], rax
    WORDS
    .long 0x53067D4B         # lsr w11, w10, #6
    .long 0x321A056B         # orr w11, w11, #0xC0
    .long 0x380015AB         # strb w11, [x13], #1
    .long 0x1200154C         # and w12, w10, #0x3F
    .long 0x3219018C         # orr w12, w12, #0x80
    .long 0x380015AC         # strb w12, [x13], #1
    WORDS_END
    call a64_emit_b_ph; mov edi, eax; mov esi, ebx; call a64_patch_b26

    # .Lchk34: check UTF-16 high+low surrogate pair -> 4-byte UTF-8
    mov edi, r12d; call a64_patch_b19_here
    WORDS
    .long 0x1216154B         # and w11, w10, #0xFC00
    .long 0x529B000C         # mov w12, #0xD800
    .long 0x6B0C017F         # cmp w11, w12
    WORDS_END
    call a64_b_ne; mov r12, rax             # b.ne .Lu3
    mov edi, 15; call a64_emit_cbz_ph; mov r13, rax     # cbz x15, .Lu3
    WORDS
    .long 0x7940012C         # ldrh w12, [x9] (peek low surrogate)
    .long 0x1216158B         # and w11, w12, #0xFC00
    .long 0x529B8008         # mov w8, #0xDC00
    .long 0x6B08017F         # cmp w11, w8
    WORDS_END
    call a64_b_ne; mov r14, rax             # b.ne .Lu3
    WORDS
    .long 0x91000929         # add x9, x9, #2
    .long 0xD10005EF         # sub x15, x15, #1
    .long 0x1200254A         # and w10, w10, #0x3FF
    .long 0x1200258C         # and w12, w12, #0x3FF
    .long 0x2A0A298A         # orr w10, w12, w10, lsl #10
    .long 0x1140414A         # add w10, w10, #0x10000
    .long 0x910011AB         # add x11, x13, #4
    .long 0xEB0E017F         # cmp x11, x14
    WORDS_END
    call a64_b_hi; mov qword ptr [rbp - 40], rax    # b.hi .Ldone
    WORDS
    .long 0x53127D4B         # lsr w11, w10, #18
    .long 0x321C0D6B         # orr w11, w11, #0xF0
    .long 0x380015AB         # strb w11, [x13], #1
    .long 0x530C7D4B         # lsr w11, w10, #12
    .long 0x1200156B         # and w11, w11, #0x3F
    .long 0x3219016B         # orr w11, w11, #0x80
    .long 0x380015AB         # strb w11, [x13], #1
    .long 0x53067D4B         # lsr w11, w10, #6
    .long 0x1200156B         # and w11, w11, #0x3F
    .long 0x3219016B         # orr w11, w11, #0x80
    .long 0x380015AB         # strb w11, [x13], #1
    .long 0x1200154C         # and w12, w10, #0x3F
    .long 0x3219018C         # orr w12, w12, #0x80
    .long 0x380015AC         # strb w12, [x13], #1
    WORDS_END
    call a64_emit_b_ph; mov edi, eax; mov esi, ebx; call a64_patch_b26

    # .Lu3: 3-byte UTF-8
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    WORD_PAIR 0x91000DAB, 0xEB0E017F        # add x11, x13, #3 ; cmp x11, x14
    call a64_b_hi; mov qword ptr [rbp - 48], rax    # b.hi .Ldone
    WORDS
    .long 0x530C7D4B         # lsr w11, w10, #12
    .long 0x321B096B         # orr w11, w11, #0xE0
    .long 0x380015AB         # strb w11, [x13], #1
    .long 0x53067D4B         # lsr w11, w10, #6
    .long 0x1200156B         # and w11, w11, #0x3F
    .long 0x3219016B         # orr w11, w11, #0x80
    .long 0x380015AB         # strb w11, [x13], #1
    .long 0x1200154C         # and w12, w10, #0x3F
    .long 0x3219018C         # orr w12, w12, #0x80
    .long 0x380015AC         # strb w12, [x13], #1
    WORDS_END
    call a64_emit_b_ph; mov edi, eax; mov esi, ebx; call a64_patch_b26

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, 0x390001BF; call a64_emit32    # strb wzr, [x13]

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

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

    WORDS
    .long 0xA9BB7BFD         # stp x29, x30, [sp, #-80]!
    .long 0xA90153F3         # stp x19, x20, [sp, #16]
    .long 0xA9025BF5         # stp x21, x22, [sp, #32]
    .long 0xA90363F7         # stp x23, x24, [sp, #48]
    .long 0xA9046BF9         # stp x25, x26, [sp, #64]
    .long 0xD12203FF         # sub sp, sp, #2176 ([64..1087]=path16, [1088..2111]=infoBuf)
    WORDS_END

    WORD_PAIR 0xAA0203F3, 0xAA0003F4  # mov x19, x2 (op) ; mov x20, x0 (path)
    mov edi, 0xAA0103F5; call a64_emit32  # mov x21, x1 (out_opt)

    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9400116; call a64_emit32    # ldr x22, [x8, #0] (ImageHandle)
    mov edi, 22; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xF9400509; call a64_word_cbz_x9    # ldr x9, [x8, #8] (SystemTable)
    mov qword ptr [rbp - 16], rax
    mov edi, 0xF9403137; call a64_emit32    # ldr x23, [x9, #0x60] (BootServices)
    mov edi, 23; call a64_emit_cbz_ph; mov qword ptr [rbp - 24], rax

    # HandleProtocol(ImageHandle, LOADED_IMAGE_GUID, &li)
    mov rdi, 0x11D295625B1B31A1
    mov rsi, 0x3B7269C9A0003F8E
    call a64_emit_uefi_guid_sp
    WORDS
    .long 0xF9000BFF         # str xzr, [sp, #16]
    .long 0xAA1603E0         # mov x0, x22
    .long 0x910003E1         # mov x1, sp
    .long 0x910043E2         # add x2, sp, #16
    .long 0xF9404EE8         # ldr x8, [x23, #0x98] (HandleProtocol)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 32], rax
    mov edi, 0xF9400BE9; call a64_word_cbz_x9    # ldr x9, [sp, #16] (li)
    mov qword ptr [rbp - 40], rax

    # op == 3: cmdline() from LoadedImage->LoadOptions (UTF-16LE -> UTF-8 in string arena)
    mov edi, 0xF1000E7F; call a64_word_b_ne    # cmp x19, #3
    mov r14, rax # b.ne .Lopen_vol
    WORD_PAIR 0xB9403139, 0xF9401D3A  # ldr w25, [x9, #48] (LoadOptionsSize) ; ldr x26, [x9, #56] (LoadOptions)
    mov edi, 0xD341FF39; call a64_emit32  # lsr x25, x25, #1 (nchars)
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax
    mov edi, 26; call a64_emit_cbz_ph; mov qword ptr [rbp - 56], rax
    WORD_PAIR 0x8B190721, 0x91000420  # add x1, x25, x25, lsl #1 ; add x0, x1, #1 (nchars*3 + 1)
    mov edi, HELPER_UEFI_TRY_ALLOC; call a64_helper_direct
    call a64_cbz_x0; mov qword ptr [rbp - 64], rax
    WORDS
    .long 0xAA0003F8         # mov x24, x0 (save dst start)
    .long 0xAA0003ED         # mov x13, x0 (dst)
    .long 0x8B19040E         # add x14, x0, x25, lsl #1
    .long 0x8B1901CE         # add x14, x14, x25 (limit = dst + nchars*3)
    .long 0xAA1A03E9         # mov x9, x26 (src CHAR16*)
    .long 0xAA1903EF         # mov x15, x25 (max units)
    WORDS_END
    call a64_emit_uefi_utf16_to_utf8
    mov edi, 0xAA1803E0; call a64_word_b    # mov x0, x24 ; b .Lret
    mov qword ptr [rbp - 160], rax

    # .Lopen_vol:
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xF9400D38; call a64_emit32    # ldr x24, [x9, #24] (DeviceHandle)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 80], rax
    mov rdi, 0x11D26459964E5B22             # SFS_GUID
    mov rsi, 0x3B7269C9A000398E
    call a64_emit_uefi_guid_sp
    WORDS
    .long 0xF9000FFF         # str xzr, [sp, #24]
    .long 0xAA1803E0         # mov x0, x24
    .long 0x910003E1         # mov x1, sp
    .long 0x910063E2         # add x2, sp, #24
    .long 0xF9404EE8         # ldr x8, [x23, #0x98] (HandleProtocol)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 88], rax
    mov edi, 0xF9400FE9; call a64_word_cbz_x9    # ldr x9, [sp, #24] (sfs)
    mov qword ptr [rbp - 96], rax
    WORDS
    .long 0xF90013FF         # str xzr, [sp, #32]
    .long 0xAA0903E0         # mov x0, x9
    .long 0x910083E1         # add x1, sp, #32
    .long 0xF9400528         # ldr x8, [x9, #8] (OpenVolume)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 104], rax
    mov edi, 0xF94013F8; call a64_emit32    # ldr x24, [sp, #32] (root)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 112], rax

    # Convert path (x20) -> UTF-16LE at [sp + 64..1087], '/' -> '\'
    WORDS
    .long 0xAA1403EB         # mov x11, x20
    .long 0x910103E9         # add x9, sp, #64
    .long 0x9110FBEA         # add x10, sp, #1086
    WORDS_END
    mov edi, 1; call a64_emit_uefi_utf8_to_utf16

    # root->Open(root, &file, path16, READ=1, 0)
    WORDS
    .long 0xF90017FF         # str xzr, [sp, #40]
    .long 0xAA1803E0         # mov x0, x24
    .long 0x9100A3E1         # add x1, sp, #40
    .long 0x910103E2         # add x2, sp, #64
    .long 0xD2800023         # mov x3, #1
    .long 0xD2800004         # mov x4, #0
    .long 0xF9400708         # ldr x8, [x24, #8] (Open)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 120], rax
    mov edi, 0xF94017F9; call a64_emit32    # ldr x25, [sp, #40] (file)
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 128], rax

    # op == 0: fileExists -> close file & root, return 1
    mov edi, 0xF100027F; call a64_word_b_ne    # cmp x19, #0
    mov r14, rax
    WORDS
    .long 0xAA1903E0
    .long 0xF9400B28
    .long 0xD63F0100
    .long 0xAA1803E0
    .long 0xF9400B08
    .long 0xD63F0100
    .long 0xD2800020         # mov x0, #1
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 168], rax

    # GetInfo(file, EFI_FILE_INFO_ID, &infoSz=1024, sp+1088)
    mov edi, r14d; call a64_patch_b19_here
    mov rdi, 0x11D26D3F09576E92             # EFI_FILE_INFO_ID
    mov rsi, 0x3B7269C9A000398E
    call a64_emit_uefi_guid_sp
    WORDS
    .long 0xD2808009         # mov x9, #1024
    .long 0xF9001BE9         # str x9, [sp, #48]
    .long 0xAA1903E0         # mov x0, x25
    .long 0x910003E1         # mov x1, sp
    .long 0x9100C3E2         # add x2, sp, #48
    .long 0x911103E3         # add x3, sp, #1088
    .long 0xF9402328         # ldr x8, [x25, #0x40] (GetInfo)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 136], rax
    mov edi, 0xF94227FA; call a64_emit32    # ldr x26, [sp, #1096] (FileSize)

    # op == 1: fileSize -> close file & root, return x26
    mov edi, 0xF100067F; call a64_word_b_ne    # cmp x19, #1
    mov r14, rax
    WORDS
    .long 0xAA1903E0
    .long 0xF9400B28
    .long 0xD63F0100
    .long 0xAA1803E0
    .long 0xF9400B08
    .long 0xD63F0100
    .long 0xAA1A03E0         # mov x0, x26
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 176], rax

    # op == 2: allocate x26 + 1 in string arena (fallible) & file->Read
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xF100035F; call a64_word_b_lt # cmp x26, #0 ; b.lt .Lclose_both_fail
    mov qword ptr [rbp - 144], rax
    mov edi, 0x91000740; call a64_emit32    # add x0, x26, #1
    mov edi, HELPER_UEFI_TRY_ALLOC; call a64_helper_direct
    call a64_cbz_x0; mov qword ptr [rbp - 152], rax
    WORD_PAIR 0xAA0003F6, 0xF9001BFA        # mov x22, x0 (str_buf) ; str x26, [sp, #48]
    mov edi, 26; call a64_emit_cbz_ph; mov r14, rax # if fsize == 0 skip Read
    WORDS
    .long 0xAA1903E0         # mov x0, x25 (file)
    .long 0x9100C3E1         # add x1, sp, #48
    .long 0xAA1603E2         # mov x2, x22
    .long 0xF9401328         # ldr x8, [x25, #0x20] (Read)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbz_x0; mov r15, rax           # cbz x0, .Lread_ok
    call a64_emit_b_ph; mov r12, rax        # b .Lclose_both_fail

    # .Lread_ok:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    WORDS
    .long 0xF9401BE9         # ldr x9, [sp, #48]
    .long 0x38296ADF         # strb wzr, [x22, x9]
    .long 0xAA1903E0
    .long 0xF9400B28
    .long 0xD63F0100
    .long 0xAA1803E0
    .long 0xF9400B08
    .long 0xD63F0100
    .long 0xD2800029         # mov x9, #1
    .long 0xF90002A9         # str x9, [x21, #0]
    .long 0xF90006B6         # str x22, [x21, #8]
    .long 0xAA1503E0         # mov x0, x21
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 184], rax

    # .Lclose_both_fail:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 136]; call a64_patch_b19
    mov edi, dword ptr [rbp - 144]; call a64_patch_b19
    mov edi, dword ptr [rbp - 152]; call a64_patch_b19
    mov edi, r12d; call a64_patch_b26
    WORD_PAIR 0xAA1903E0, 0xF9400B28
    call a64_blr_x8

    # .Lclose_root_fail:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 120]; call a64_patch_b19
    mov edi, dword ptr [rbp - 128]; call a64_patch_b19
    WORD_PAIR 0xAA1803E0, 0xF9400B08
    call a64_blr_x8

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
    mov edi, dword ptr [rbp - 80];  call a64_patch_b19
    mov edi, dword ptr [rbp - 88];  call a64_patch_b19
    mov edi, dword ptr [rbp - 96];  call a64_patch_b19
    mov edi, dword ptr [rbp - 104]; call a64_patch_b19
    mov edi, dword ptr [rbp - 112]; call a64_patch_b19
    mov edi, 0xF100027F; call a64_word_b_ne    # cmp x19, #0
    mov r12, rax
    call a64_zero_x0    # mov x0, #0
    call a64_emit_b_ph; mov r13, rax
    mov edi, r12d; call a64_patch_b19_here
    mov edi, 0xF100067F; call a64_word_b_ne    # cmp x19, #1
    mov r12, rax
    mov edi, 0x92800000; call a64_word_b    # mov x0, #-1
    mov r14, rax
    mov edi, r12d; call a64_patch_b19_here
    mov edi, 0xF1000E7F; call a64_word_b_ne    # cmp x19, #3
    mov r12, rax
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0x9103FD00; call a64_word_b    # add x0, x8, #255 (always NUL)
    mov r15, rax
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0xF90002BF, 0xF90006BF  # str xzr, [x21, #0] ; str xzr, [x21, #8]
    mov edi, 0xAA1503E0; call a64_emit32  # mov x0, x21

    # .Lret:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 160]; call a64_patch_b26
    mov edi, dword ptr [rbp - 168]; call a64_patch_b26
    mov edi, dword ptr [rbp - 176]; call a64_patch_b26
    mov edi, dword ptr [rbp - 184]; call a64_patch_b26
    mov edi, r13d; call a64_patch_b26
    mov edi, r14d; call a64_patch_b26
    mov edi, r15d; call a64_patch_b26
    WORDS
    .long 0x912203FF         # add sp, sp, #2176
    .long 0xA9446BF9         # ldp x25, x26, [sp, #64]
    .long 0xA94363F7         # ldp x23, x24, [sp, #48]
    .long 0xA9425BF5         # ldp x21, x22, [sp, #32]
    .long 0xA94153F3         # ldp x19, x20, [sp, #16]
    .long 0xA8C57BFD         # ldp x29, x30, [sp], #80
    .long 0xD65F03C0         # ret
    WORDS_END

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
    sub rsp, 160
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_BOOT * 8], rax

    WORDS
    .long 0xA9BB7BFD         # stp x29, x30, [sp, #-80]!
    .long 0xA90153F3         # stp x19, x20, [sp, #16]
    .long 0xA9025BF5         # stp x21, x22, [sp, #32]
    .long 0xA90363F7         # stp x23, x24, [sp, #48]
    .long 0xA9046BF9         # stp x25, x26, [sp, #64]
    .long 0xD11203FF         # sub sp, sp, #1152 ([64..1087]=path16)
    WORDS_END

    WORD_PAIR 0xAA0003F3, 0xAA0103F4  # mov x19, x0 (path) ; mov x20, x1 (cmdline)

    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9400116; call a64_emit32    # ldr x22, [x8, #0] (ImageHandle)
    mov edi, 22; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xF9400509; call a64_word_cbz_x9    # ldr x9, [x8, #8] (SystemTable)
    mov qword ptr [rbp - 16], rax
    mov edi, 0xF9403137; call a64_emit32    # ldr x23, [x9, #0x60] (BootServices)
    mov edi, 23; call a64_emit_cbz_ph; mov qword ptr [rbp - 24], rax

    # 1. HandleProtocol(ImageHandle, LOADED_IMAGE_GUID, sp+16) -> DeviceHandle
    mov rdi, 0x11D295625B1B31A1
    mov rsi, 0x3B7269C9A0003F8E
    call a64_emit_uefi_guid_sp
    WORDS
    .long 0xF9000BFF         # str xzr, [sp, #16]
    .long 0xAA1603E0
    .long 0x910003E1
    .long 0x910043E2
    .long 0xF9404EE8         # HandleProtocol
    .long 0xD63F0100
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 64], rax # -> .Ldone
    mov edi, 0xF9400BE9; call a64_word_cbz_x9    # ldr x9, [sp, #16] (li)
    mov qword ptr [rbp - 32], rax
    mov edi, 0xF9400D38; call a64_emit32    # ldr x24, [x9, #24] (DeviceHandle)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 40], rax

    # 2. HandleProtocol(DeviceHandle, DEVPATH_GUID, sp+24) -> baseDp
    mov rdi, 0x11D26D3F09576E91             # DEVPATH_GUID
    mov rsi, 0x3B7269C9A000398E
    call a64_emit_uefi_guid_sp
    WORDS
    .long 0xF9000FFF         # str xzr, [sp, #24]
    .long 0xAA1803E0
    .long 0x910003E1
    .long 0x910063E2
    .long 0xF9404EE8         # HandleProtocol
    .long 0xD63F0100
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 72], rax
    mov edi, 0xF9400FF8; call a64_emit32    # ldr x24, [sp, #24] (baseDp)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax

    # 3. Walk baseDp (x24) -> x26 = baseLen
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov r12, qword ptr [rip + g_code_len]
    WORD_PAIR 0x38696B0A, 0x7101FD5F  # ldrb w10, [x24, x9] ; cmp w10, #0x7F
    call a64_b_ne; mov r13, rax
    WORD_PAIR 0x9100052B, 0x386B6B0A  # add x11, x9, #1 ; ldrb w10, [x24, x11]
    mov edi, 0x7103FD5F; call a64_word_b_eq  # cmp w10, #0xFF
    mov r14, rax # b.eq .Ldp_found
    mov edi, r13d; call a64_patch_b19_here
    WORD_PAIR 0x9100092B, 0x786B6B0A  # add x11, x9, #2 ; ldrh w10, [x24, x11]
    mov edi, 0x7100115F; call a64_word_b_lo  # cmp w10, #4
    mov r15, rax # b.lo .Ldp_found
    mov edi, 0x8B0A0129; call a64_word_b    # add x9, x9, x10
    call a64_patch_b26_r12
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0xAA0903FA; call a64_emit32    # mov x26, x9 (baseLen)

    # 4. Convert path (x19) -> UTF-16LE at [sp + 64..1087], '/' -> '\', x21 = pathBytes (incl. NUL)
    WORDS
    .long 0xAA1303EB         # mov x11, x19
    .long 0x910103E9         # add x9, sp, #64
    .long 0x9110FBEA         # add x10, sp, #1086
    WORDS_END
    mov edi, 1; call a64_emit_uefi_utf8_to_utf16
    WORDS
    .long 0x910103EC         # add x12, sp, #64
    .long 0xCB0C0135         # sub x21, x9, x12
    .long 0x91000AB5         # add x21, x21, #2 (pathBytes incl. NUL)
    WORDS_END

    # 5. AllocatePool(2, x26 + x21 + 8, sp+32) -> x25 = dpBuf
    WORDS
    .long 0xF90013FF         # str xzr, [sp, #32]
    .long 0xD2800040         # mov x0, #2
    .long 0x8B150341         # add x1, x26, x21
    .long 0x91002021         # add x1, x1, #8
    .long 0x910083E2         # add x2, sp, #32
    .long 0xF94022E8         # AllocatePool
    .long 0xD63F0100
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 80], rax
    mov edi, 0xF94013F9; call a64_emit32    # ldr x25, [sp, #32] (dpBuf)
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 56], rax

    # Copy baseDp + MEDIA_FILEPATH_DP + End node
    WORD_PAIR 0xAA1903E0, 0xAA1803E1  # mov x0, x25 ; mov x1, x24
    mov edi, 0xAA1A03E2; call a64_emit32  # mov x2, x26
    call a64_emit_memcpy_x0_x1_x2
    WORDS
    .long 0x8B1A0329         # add x9, x25, x26
    .long 0x5280008A         # mov w10, #4
    .long 0x3900012A         # strb w10, [x9, #0]
    .long 0x3900052A         # strb w10, [x9, #1]
    .long 0x110012AA         # add w10, w21, #4
    .long 0x7900052A         # strh w10, [x9, #2]
    .long 0x91001120         # add x0, x9, #4
    .long 0x910103E1         # add x1, sp, #64
    .long 0xAA1503E2         # mov x2, x21
    WORDS_END
    call a64_emit_memcpy_x0_x1_x2
    WORDS
    .long 0x91001129         # add x9, x9, #4
    .long 0x8B150129         # add x9, x9, x21
    .long 0x52800FEA         # mov w10, #0x7F
    .long 0x3900012A         # strb w10, [x9, #0]
    .long 0x52801FEA         # mov w10, #0xFF
    .long 0x3900052A         # strb w10, [x9, #1]
    .long 0x5280008A         # mov w10, #4
    .long 0x7900052A         # strh w10, [x9, #2]
    WORDS_END

    # 6. LoadImage(0, ImageHandle, dpBuf, NULL, 0, sp+40) & FreePool(dpBuf)
    WORDS
    .long 0xF90017FF         # str xzr, [sp, #40]
    .long 0xD2800000         # mov x0, #0
    .long 0xAA1603E1         # mov x1, x22
    .long 0xAA1903E2         # mov x2, x25
    .long 0xD2800003         # mov x3, #0
    .long 0xD2800004         # mov x4, #0
    .long 0x9100A3E5         # add x5, sp, #40
    .long 0xF94066E8         # ldr x8, [x23, #0xC8] (LoadImage)
    .long 0xD63F0100
    .long 0xAA0003FA         # mov x26, x0 (status)
    .long 0xAA1903E0         # mov x0, x25
    .long 0xF94026E8         # FreePool
    .long 0xD63F0100
    WORDS_END
    mov edi, 26; call a64_emit_cbz_ph; mov r12, rax
    # LoadImage failed (x26 != 0): if childHandle ([sp, #40]) is non-null (e.g. EFI_SECURITY_VIOLATION), UnloadImage
    WORDS
    .long 0xF94017E0         # ldr x0, [sp, #40] (childHandle)
    .long 0xB4000060         # cbz x0, +12 (skip UnloadImage)
    .long 0xF94072E8         # ldr x8, [x23, #0xE0] (UnloadImage)
    .long 0xD63F0100         # blr x8
    WORDS_END
    mov edi, 0xAA1A03E0; call a64_word_b    # mov x0, x26
    mov qword ptr [rbp - 88], rax

    # 7. Optional LoadOptions from cmdline (x20)
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0xF94017F9, 0xD2800018  # ldr x25, [sp, #40] (childHandle) ; mov x24, #0 (optBuf = NULL)
    mov edi, 20; call a64_emit_cbz_ph; mov qword ptr [rbp - 96], rax
    mov edi, 0x39400289; call a64_word_cbz_x9    # ldrb w9, [x20]
    mov qword ptr [rbp - 104], rax
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x38696A8A; call a64_word_cbz_x10    # ldrb w10, [x20, x9]
    mov r13, rax
    mov edi, 0x91000529; call a64_word_b    # add x9, x9, #1
    call a64_patch_b26_r12
    mov edi, r13d; call a64_patch_b19_here
    WORDS
    .long 0x9100053A         # add x26, x9, #1
    .long 0xD37FFB5A         # lsl x26, x26, #1 (cmdBytes)
    .long 0xF9001BFF         # str xzr, [sp, #48]
    .long 0xD2800040         # mov x0, #2
    .long 0xAA1A03E1         # mov x1, x26
    .long 0x9100C3E2         # add x2, sp, #48
    .long 0xF94022E8         # AllocatePool
    .long 0xD63F0100
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 112], rax
    mov edi, 0xF9401BF8; call a64_emit32    # ldr x24, [sp, #48] (optBuf)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 120], rax
    WORDS
    .long 0xAA1403EB         # mov x11, x20 (cmdline)
    .long 0xAA1803E9         # mov x9, x24 (optBuf)
    .long 0x8B1A030A         # add x10, x24, x26
    .long 0xD100094A         # sub x10, x10, #2 (limit)
    WORDS_END
    xor edi, edi; call a64_emit_uefi_utf8_to_utf16
    WORD_PAIR 0xCB18013A, 0x91000B5A        # sub x26, x9, x24 ; add x26, x26, #2 (actual LoadOptionsSize)
    mov rdi, 0x11D295625B1B31A1             # LOADED_IMAGE_GUID
    mov rsi, 0x3B7269C9A0003F8E
    call a64_emit_uefi_guid_sp
    WORDS
    .long 0xF9001FFF         # str xzr, [sp, #56]
    .long 0xAA1903E0         # mov x0, x25 (childHandle)
    .long 0x910003E1         # mov x1, sp
    .long 0x9100E3E2         # add x2, sp, #56
    .long 0xF9404EE8         # HandleProtocol
    .long 0xD63F0100
    WORDS_END
    call a64_cbnz_x0; mov r13, rax
    mov edi, 0xF9401FE9; call a64_word_cbz_x9    # ldr x9, [sp, #56]
    mov r14, rax
    WORD_PAIR 0xB900313A, 0xF9001D38  # str w26, [x9, #48] (LoadOptionsSize) ; str x24, [x9, #56] (LoadOptions)

    # 8. StartImage(childHandle, NULL, NULL)
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 96];  call a64_patch_b19
    mov edi, dword ptr [rbp - 104]; call a64_patch_b19
    WORDS
    .long 0xAA1903E0         # mov x0, x25
    .long 0xD2800001         # mov x1, #0
    .long 0xD2800002         # mov x2, #0
    .long 0xF9406AE8         # ldr x8, [x23, #0xD0] (StartImage)
    .long 0xD63F0100
    .long 0xAA0003FA         # mov x26, x0 (status)
    WORDS_END
    mov edi, 24; call a64_emit_cbz_ph; mov r12, rax
    WORD_PAIR 0xAA1803E0, 0xF94026E8  # mov x0, x24 ; FreePool
    call a64_blr_x8
    mov edi, r12d; call a64_patch_b19_here
    mov edi, 0xAA1A03E0; call a64_word_b    # mov x0, x26
    mov r15, rax

    # .Lfail_m1 / .Lfail_status: cmdline attach failed -> free optBuf if any, UnloadImage(child), return status / -1
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 120]; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 112]; call a64_patch_b19
    mov edi, r13d; call a64_patch_b19
    WORDS
    .long 0xAA0003FA         # mov x26, x0 (save error status)
    .long 0xB4000098         # cbz x24, +16 (skip FreePool)
    .long 0xAA1803E0         # mov x0, x24
    .long 0xF94026E8         # ldr x8, [x23, #0x48] (FreePool)
    .long 0xD63F0100         # blr x8
    .long 0xAA1903E0         # mov x0, x25 (childHandle)
    .long 0xF94072E8         # ldr x8, [x23, #0xE0] (UnloadImage)
    .long 0xD63F0100         # blr x8
    WORDS_END
    mov edi, 0xAA1A03E0; call a64_word_b    # mov x0, x26
    mov qword ptr [rbp - 128], rax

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
    mov edi, dword ptr [rbp - 64];  call a64_patch_b19
    mov edi, dword ptr [rbp - 72];  call a64_patch_b19
    mov edi, dword ptr [rbp - 80];  call a64_patch_b19
    mov edi, dword ptr [rbp - 88];  call a64_patch_b26
    mov edi, dword ptr [rbp - 128]; call a64_patch_b26
    mov edi, r15d; call a64_patch_b26
    WORDS
    .long 0x911203FF         # add sp, sp, #1152
    .long 0xA9446BF9
    .long 0xA94363F7
    .long 0xA9425BF5
    .long 0xA94153F3
    .long 0xA8C57BFD
    .long 0xD65F03C0         # ret
    WORDS_END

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

    WORDS
    .long 0xA9BD7BFD         # stp x29, x30, [sp, #-48]!
    .long 0xA90153F3         # stp x19, x20, [sp, #16]
    .long 0xA9025BF5         # stp x21, x22, [sp, #32]
    .long 0xD10083FF         # sub sp, sp, #32 ([0..15]=GUID,[16]=gop/infoSz,[24]=qInfo)
    .long 0xAA0003F3         # mov x19, x0 (op)
    .long 0xAA0103F4         # mov x20, x1 (mode_arg)
    WORDS_END

    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xAA0803F6; call a64_emit32    # mov x22, x8 (&uefi_data)
    mov edi, 0xF94012C9; call a64_word_cbnz_x9 # ldr x9, [x22, #32] (UEFI_DATA_EXITED) ; cbnz x9, .Lfail
    mov qword ptr [rbp - 184], rax
    mov edi, 0xF94016D5; call a64_emit32    # ldr x21, [x22, #40] (UEFI_DATA_GOP)
    mov edi, 21; call a64_emit_cbnz_ph; mov r15, rax # cbnz x21, .Lhave_gop (cache hit!)
    mov edi, 0xF94006C8; call a64_emit32    # ldr x8, [x22, #8] (SystemTable)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xF9403108; call a64_emit32    # ldr x8, [x8, #0x60] (BootServices)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax

    mov rdi, 0x4A3823DC9042A9DE
    mov rsi, 0x6A5180D0DE7AFB96
    call a64_emit_uefi_guid_sp
    WORDS
    .long 0xF9000BFF         # str xzr, [sp, #16] (gop = NULL)
    .long 0x910003E0         # mov x0, sp
    .long 0xAA1F03E1         # mov x1, xzr
    .long 0x910043E2         # add x2, sp, #16
    .long 0xF940A109         # ldr x9, [x8, #0x140] (LocateProtocol)
    .long 0xD63F0120         # blr x9
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 24], rax
    mov edi, 0xF9400BF5; call a64_word_cbz_x21    # ldr x21, [sp, #16] (gop)
    mov qword ptr [rbp - 32], rax
    mov edi, 0xF90016D5; call a64_emit32    # str x21, [x22, #40] (cache UEFI_DATA_GOP)
    # .Lhave_gop:
    mov edi, r15d; call a64_patch_b19_here
    mov edi, 0xF9400EA9; call a64_word_cbz_x9    # ldr x9, [x21, #0x18] (mode)
    mov qword ptr [rbp - 40], rax

    # op 6: gopModeCount() -> mode->MaxMode
    mov edi, 0xF1001A7F; call a64_word_b_ne    # cmp x19, #6
    mov r12, rax
    mov edi, 0xB9400120; call a64_word_b    # ldr w0, [x9, #0]
    mov qword ptr [rbp - 104], rax
    mov edi, r12d; call a64_patch_b19_here

    # op 7: gopMode() -> mode->Mode
    mov edi, 0xF1001E7F; call a64_word_b_ne    # cmp x19, #7
    mov r12, rax
    mov edi, 0xB9400520; call a64_word_b    # ldr w0, [x9, #4]
    mov qword ptr [rbp - 112], rax
    mov edi, r12d; call a64_patch_b19_here

    # op 8 (gopModeWidth) / op 9 (gopModeHeight): gop->QueryMode
    mov edi, 0xF100227F; call a64_word_b_eq    # cmp x19, #8
    mov r13, rax
    mov edi, 0xF100267F; call a64_word_b_ne    # cmp x19, #9
    mov r12, rax
    mov edi, r13d; call a64_patch_b19_here
    mov edi, 0xF100029F; call a64_word_b_lt    # cmp x20, #0
    mov qword ptr [rbp - 120], rax # b.lt fail
    WORD_PAIR 0xB940012B, 0xEB0B029F  # ldr w11, [x9, #0] (MaxMode) ; cmp x20, x11
    call a64_b_hs; mov qword ptr [rbp - 128], rax  # b.hs fail
    WORDS
    .long 0xF9000BFF         # str xzr, [sp, #16]
    .long 0xF9000FFF         # str xzr, [sp, #24]
    .long 0xAA1503E0         # mov x0, x21 (gop)
    .long 0xAA1403E1         # mov x1, x20 (mode)
    .long 0x910043E2         # add x2, sp, #16 (&infoSize)
    .long 0x910063E3         # add x3, sp, #24 (&qInfo)
    .long 0xF94002A8         # ldr x8, [x21, #0] (QueryMode)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 136], rax
    mov edi, 0xF9400FE9; call a64_word_cbz_x9    # ldr x9, [sp, #24] (qInfo)
    mov qword ptr [rbp - 144], rax
    WORD_PAIR 0xB9400534, 0xF100267F  # ldr w20, [x9, #4] (width) ; cmp x19, #9
    call a64_b_ne; mov r14, rax
    mov edi, 0xB9400934; call a64_emit32    # ldr w20, [x9, #8] (height)
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0xAA0903E0, 0xF94006C8  # mov x0, x9 ; ldr x8, [x22, #8] (SystemTable)
    WORD_PAIR 0xF9403108, 0xF9402508  # ldr x8, [x8, #0x60] (BootServices) ; ldr x8, [x8, #0x48] (FreePool)
    WORD_PAIR 0xD63F0100, 0xAA1403E0  # blr x8 ; mov x0, x20
    call a64_emit_b_ph; mov qword ptr [rbp - 152], rax
    mov edi, r12d; call a64_patch_b19_here

    # op 10: gopSetMode(mode) -> bool
    mov edi, 0xF1002A7F; call a64_word_b_ne    # cmp x19, #10
    mov r12, rax
    mov edi, 0xF100029F; call a64_word_b_lt    # cmp x20, #0
    mov qword ptr [rbp - 160], rax # b.lt fail
    WORD_PAIR 0xB940012B, 0xEB0B029F  # ldr w11, [x9, #0] (MaxMode) ; cmp x20, x11
    call a64_b_hs; mov qword ptr [rbp - 168], rax  # b.hs fail
    WORDS
    .long 0xAA1503E0         # mov x0, x21 (gop)
    .long 0xAA1403E1         # mov x1, x20 (mode)
    .long 0xF94006A8         # ldr x8, [x21, #8] (SetMode)
    .long 0xD63F0100         # blr x8
    .long 0xF100001F         # cmp x0, #0
    .long 0x9A9F17E0         # cset x0, eq
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 176], rax
    mov edi, r12d; call a64_patch_b19_here

    mov edi, 0xF940052A; call a64_word_cbz_x10    # ldr x10, [x9, #0x08] (info)
    mov qword ptr [rbp - 48], rax

    # op 0..5 dispatch
    mov edi, 0xF100027F; call a64_word_b_ne    # cmp x19, #0
    mov r12, rax
    mov edi, 0xB9400540; call a64_word_b    # ldr w0, [x10, #4] (width)
    mov qword ptr [rbp - 56], rax
    mov edi, r12d; call a64_patch_b19_here

    mov edi, 0xF100067F; call a64_word_b_ne    # cmp x19, #1
    mov r12, rax
    mov edi, 0xB9400940; call a64_word_b    # ldr w0, [x10, #8] (height)
    mov qword ptr [rbp - 64], rax
    mov edi, r12d; call a64_patch_b19_here

    mov edi, 0xF1000A7F; call a64_word_b_ne    # cmp x19, #2
    mov r12, rax
    mov edi, 0xB9402140; call a64_word_b    # ldr w0, [x10, #0x20] (stride)
    mov qword ptr [rbp - 72], rax
    mov edi, r12d; call a64_patch_b19_here

    mov edi, 0xF1000E7F; call a64_word_b_ne    # cmp x19, #3
    mov r12, rax
    mov edi, 0xB9400D40; call a64_word_b    # ldr w0, [x10, #0x0C] (pixelFormat)
    mov qword ptr [rbp - 80], rax
    mov edi, r12d; call a64_patch_b19_here

    mov edi, 0xF100127F; call a64_word_b_ne    # cmp x19, #4
    mov r12, rax
    mov edi, 0xF9400D20; call a64_word_b    # ldr x0, [x9, #0x18] (FrameBufferBase)
    mov qword ptr [rbp - 88], rax
    mov edi, r12d; call a64_patch_b19_here

    mov edi, 0xF9401120; call a64_word_b    # ldr x0, [x9, #0x20] (FrameBufferSize)
    mov qword ptr [rbp - 96], rax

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
    mov edi, dword ptr [rbp - 184]; call a64_patch_b19
    WORD_PAIR 0xD2800000, 0xF1000E7F  # mov x0, #0 ; cmp x19, #3
    call a64_b_eq; mov r13, rax
    mov edi, 0xF1001E7F; call a64_word_b_ne    # cmp x19, #7
    mov r12, rax
    mov edi, r13d; call a64_patch_b19_here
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
    WORDS
    .long 0x910083FF         # add sp, sp, #32
    .long 0xA9425BF5         # ldp x21, x22, [sp, #32]
    .long 0xA94153F3         # ldp x19, x20, [sp, #16]
    .long 0xA8C37BFD         # ldp x29, x30, [sp], #48
    .long 0xD65F03C0         # ret
    WORDS_END

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_blt_helper(): __rt_uefi_blt(x0=x, x1=y, x2=w, x3=h, x4=rgb) — clipped + cached GOP
a64_emit_uefi_blt_helper:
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
    mov qword ptr [rcx + HELPER_UEFI_BLT * 8], rax

    WORDS
    .long 0xA9BC7BFD         # stp x29, x30, [sp, #-64]!
    .long 0xA90153F3         # stp x19, x20, [sp, #16]
    .long 0xA9025BF5         # stp x21, x22, [sp, #32]
    .long 0xA90363F7         # stp x23, x24, [sp, #48]
    .long 0xD10103FF         # sub sp, sp, #64
    WORDS_END

    WORDS
    .long 0xAA0003F3         # mov x19, x0 (x)
    .long 0xAA0103F4         # mov x20, x1 (y)
    .long 0xAA0203F5         # mov x21, x2 (w)
    .long 0xAA0303F6         # mov x22, x3 (h)
    .long 0xAA0403F7         # mov x23, x4 (rgb)
    WORDS_END

    # Empty size guard: w <= 0 or h <= 0 -> return (negative x/y are clipped below)
    mov edi, 0xF10002BF; call a64_word_b_le    # cmp x21, #0 ; b.le done
    mov qword ptr [rbp - 8], rax
    mov edi, 0xF10002DF; call a64_word_b_le    # cmp x22, #0 ; b.le done
    mov qword ptr [rbp - 16], rax

    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xAA0803F8; call a64_emit32    # mov x24, x8 (&uefi_data)
    mov edi, 0xF9401309; call a64_word_cbnz_x9 # ldr x9, [x24, #32] (UEFI_DATA_EXITED)
    mov qword ptr [rbp - 24], rax
    mov edi, 0xF9401708; call a64_emit32    # ldr x8, [x24, #40] (UEFI_DATA_GOP)
    mov edi, 8; call a64_emit_cbnz_ph; mov r15, rax  # cache hit!
    mov edi, 0xF9400708; call a64_emit32    # ldr x8, [x24, #8] (SystemTable)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 40], rax
    mov edi, 0xF9403108; call a64_emit32    # ldr x8, [x8, #0x60] (BootServices)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax

    mov rdi, 0x4A3823DC9042A9DE
    mov rsi, 0x6A5180D0DE7AFB96
    call a64_emit_uefi_guid_sp
    WORDS
    .long 0xF9000BFF         # str xzr, [sp, #16]
    .long 0x910003E0         # mov x0, sp
    .long 0xAA1F03E1         # mov x1, xzr
    .long 0x910043E2         # add x2, sp, #16
    .long 0xF940A109         # ldr x9, [x8, #0x140] (LocateProtocol)
    .long 0xD63F0120         # blr x9
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 56], rax
    mov edi, 0xF9400BE8; call a64_emit32    # ldr x8, [sp, #16] (gop)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 64], rax
    mov edi, 0xF9001708; call a64_emit32    # str x8, [x24, #40] (cache UEFI_DATA_GOP)

    # .Lhave_gop (x8 = gop): clip x19(x), x20(y), x21(w), x22(h) to gop->Mode->Info
    mov edi, r15d; call a64_patch_b19_here
    mov edi, 0xF9400D09; call a64_word_cbz_x9 # ldr x9, [x8, #0x18] (mode)
    mov qword ptr [rbp - 72], rax
    mov edi, 0xF940052A; call a64_word_cbz_x10 # ldr x10, [x9, #0x08] (info)
    mov qword ptr [rbp - 80], rax
    WORD_PAIR 0xB940054B, 0xB940094C        # ldr w11, [x10, #4] (sw) ; ldr w12, [x10, #8] (sh)
    mov edi, 11; call a64_emit_cbz_ph; mov qword ptr [rbp - 88], rax
    call a64_cbz_x12; mov qword ptr [rbp - 96], rax
    # Clip X: if x >= sw -> done; if x < 0 -> w += x, if w <= 0 -> done, x = 0; w = min(w, sw - x)
    mov edi, 0xEB0B027F; call a64_word_b_ge # cmp x19, x11 ; b.ge done
    mov qword ptr [rbp - 104], rax
    mov edi, 0xF100027F; call a64_word_b_ge # cmp x19, #0 ; b.ge .Lx_nonneg
    mov r12, rax
    mov edi, 0x8B1302B5; call a64_emit32    # add x21, x21, x19
    mov edi, 0xF10002BF; call a64_word_b_le # cmp x21, #0 ; b.le done
    mov qword ptr [rbp - 112], rax
    mov edi, 0xD2800013; call a64_emit32    # mov x19, #0
    mov edi, r12d; call a64_patch_b19_here
    WORDS
    .long 0xCB13016D         # sub x13, x11, x19 (maxW = sw - x)
    .long 0xEB0D02BF         # cmp x21, x13
    .long 0x9A95C1B5         # csel x21, x13, x21, gt
    WORDS_END
    # Clip Y: if y >= sh -> done; if y < 0 -> h += y, if h <= 0 -> done, y = 0; h = min(h, sh - y)
    mov edi, 0xEB0C029F; call a64_word_b_ge # cmp x20, x12 ; b.ge done
    mov qword ptr [rbp - 120], rax
    mov edi, 0xF100029F; call a64_word_b_ge # cmp x20, #0 ; b.ge .Ly_nonneg
    mov r12, rax
    mov edi, 0x8B1402D6; call a64_emit32    # add x22, x22, x20
    mov edi, 0xF10002DF; call a64_word_b_le # cmp x22, #0 ; b.le done
    mov qword ptr [rbp - 32], rax
    mov edi, 0xD2800014; call a64_emit32    # mov x20, #0
    mov edi, r12d; call a64_patch_b19_here
    WORDS
    .long 0xCB14018D         # sub x13, x12, x20 (maxH = sh - y)
    .long 0xEB0D02DF         # cmp x22, x13
    .long 0x9A96C1B6         # csel x22, x13, x22, gt
    WORDS_END

    # Call gop->Blt(gop, &pixel, EfiBltVideoFill=0, 0, 0, x, y, w, h, 0)
    WORDS
    .long 0x12005EE9         # and w9, w23, #0x00FFFFFF
    .long 0xB9001BE9         # str w9, [sp, #24]
    .long 0xF90003F6         # str x22, [sp, #0] (Height)
    .long 0xF90007FF         # str xzr, [sp, #8] (Delta=0)
    .long 0xAA0803E0         # mov x0, x8 (gop)
    .long 0x910063E1         # add x1, sp, #24 (&pixel)
    .long 0xAA1F03E2         # mov x2, xzr (EfiBltVideoFill)
    .long 0xAA1F03E3         # mov x3, xzr (SourceX)
    .long 0xAA1F03E4         # mov x4, xzr (SourceY)
    .long 0xAA1303E5         # mov x5, x19 (DestX)
    .long 0xAA1403E6         # mov x6, x20 (DestY)
    .long 0xAA1503E7         # mov x7, x21 (Width)
    .long 0xF9400909         # ldr x9, [x8, #0x10] (gop->Blt)
    .long 0xD63F0120         # blr x9
    WORDS_END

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
    mov edi, dword ptr [rbp - 120]; call a64_patch_b19
    WORDS
    .long 0x910103FF         # add sp, sp, #64
    .long 0xA94363F7
    .long 0xA9425BF5
    .long 0xA94153F3
    .long 0xA8C47BFD
    .long 0xD65F03C0         # ret
    WORDS_END

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_sys_helper(): __rt_uefi_sys(x0=arg0, x1=arg1, x2=op)
#   0=allocatePages, 1=freePages, 2=exitBootServices, 3=locateProtocol, 4=configTable, 5=setWatchdog, 6=exitBootServicesMap
a64_emit_uefi_sys_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 224
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_SYS * 8], rax

    WORDS
    .long 0xA9BC7BFD         # stp x29, x30, [sp, #-64]!
    .long 0xA90153F3         # stp x19, x20, [sp, #16]
    .long 0xA9025BF5         # stp x21, x22, [sp, #32]
    .long 0xA90363F7         # stp x23, x24, [sp, #48]
    .long 0xD10103FF         # sub sp, sp, #64
    WORDS_END

    WORD_PAIR 0xAA0003F3, 0xAA0103F4  # mov x19, x0 (arg0) ; mov x20, x1 (arg1)
    mov edi, 0xAA0203F5; call a64_emit32  # mov x21, x2 (op)

    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    WORD_PAIR 0xF9400116, 0xF9400517  # ldr x22, [x8, #0] (ImageHandle) ; ldr x23, [x8, #8] (SystemTable)
    mov edi, 23; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax

    # op == 4: configTable(guidLo=x19, guidHi=x20) -> VendorTable | 0 (works without BootServices too)
    mov edi, 0xF10012BF; call a64_word_b_ne    # cmp x21, #4
    mov r12, rax
    mov edi, 0xF94036E9; call a64_word_cbz_x9    # ldr x9, [x23, #0x68] (NumberOfTableEntries)
    mov qword ptr [rbp - 120], rax
    mov edi, 0xF9403AEA; call a64_word_cbz_x10    # ldr x10, [x23, #0x70] (ConfigurationTable)
    mov qword ptr [rbp - 128], rax
    mov r13, qword ptr [rip + g_code_len]   # .Lcfg_loop:
    WORD_PAIR 0xF940014B, 0xEB13017F  # ldr x11, [x10, #0] ; cmp x11, x19
    call a64_b_ne; mov r14, rax
    WORD_PAIR 0xF940054C, 0xEB14019F  # ldr x12, [x10, #8] ; cmp x12, x20
    call a64_b_ne; mov r15, rax
    mov edi, 0xF9400940; call a64_word_b    # ldr x0, [x10, #16] (VendorTable)
    mov qword ptr [rbp - 136], rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    WORD_PAIR 0x9100614A, 0xF1000529  # add x10, x10, #24 ; subs x9, x9, #1
    call a64_b_ne
    call a64_patch_b19_r13
    call a64_emit_b_ph; mov qword ptr [rbp - 144], rax # b zero
    mov edi, r12d; call a64_patch_b19_here

    mov edi, 0xF9401109; call a64_emit32    # ldr x9, [x8, #32] (UEFI_DATA_EXITED)
    mov edi, 9; call a64_emit_cbnz_ph; mov qword ptr [rbp - 184], rax
    mov edi, 0xF94032F8; call a64_emit32    # ldr x24, [x23, #0x60] (BootServices)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax

    # op == 5: setWatchdog(seconds=x19) -> bool
    mov edi, 0xF10016BF; call a64_word_b_ne    # cmp x21, #5
    mov r12, rax
    mov edi, 0xF100027F; call a64_word_b_lt    # cmp x19, #0
    mov qword ptr [rbp - 152], rax # b.lt zero
    WORDS
    .long 0xAA1303E0         # mov x0, x19
    .long 0xD2A00021         # mov x1, #0x10000
    .long 0xD2800002         # mov x2, #0
    .long 0xD2800003         # mov x3, #0
    .long 0xF9408308         # ldr x8, [x24, #0x100] (SetWatchdogTimer)
    .long 0xD63F0100         # blr x8
    .long 0xF100001F         # cmp x0, #0
    .long 0x9A9F17E0         # cset x0, eq
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 160], rax
    mov edi, r12d; call a64_patch_b19_here

    # op == 0: allocatePages(pages=x19) -> physAddr | 0
    mov edi, 0xF10002BF; call a64_word_b_ne    # cmp x21, #0
    mov r12, rax
    mov edi, 0xF100027F; call a64_word_b_le    # cmp x19, #0
    mov qword ptr [rbp - 24], rax  # b.le zero
    WORDS
    .long 0xF90003FF         # str xzr, [sp, #0] (physAddr)
    .long 0xAA1F03E0         # mov x0, xzr (AllocateAnyPages=0)
    .long 0xD2800041         # mov x1, #2 (EfiLoaderData)
    .long 0xAA1303E2         # mov x2, x19 (pages)
    .long 0x910003E3         # mov x3, sp (&physAddr)
    .long 0xF9401708         # ldr x8, [x24, #0x28] (AllocatePages)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 32], rax
    mov edi, 0xF94003E0; call a64_word_b    # ldr x0, [sp, #0]
    mov qword ptr [rbp - 64], rax
    mov edi, r12d; call a64_patch_b19_here

    # op == 1: freePages(addr=x19, pages=x20) -> 0
    mov edi, 0xF10006BF; call a64_word_b_ne    # cmp x21, #1
    mov r12, rax
    mov edi, 19; call a64_emit_cbz_ph; mov qword ptr [rbp - 40], rax
    mov edi, 0xF100029F; call a64_word_b_le    # cmp x20, #0
    mov qword ptr [rbp - 48], rax
    WORD_PAIR 0xAA1303E0, 0xAA1403E1  # mov x0, x19 ; mov x1, x20
    WORD_PAIR 0xF9401B08, 0xD63F0100  # ldr x8, [x24, #0x30] (FreePages) ; blr x8
    call a64_emit_b_ph; mov qword ptr [rbp - 72], rax  # jump to zero
    mov edi, r12d; call a64_patch_b19_here

    # op == 2 (exitBootServices) / op == 6 (exitBootServicesMap(out_ptr, out_len)) -> EFI_STATUS
    mov edi, 0xF1000ABF; call a64_word_b_eq    # cmp x21, #2
    mov r13, rax                               # -> .Lebs_no_out
    mov edi, 0xF1001ABF; call a64_word_b_ne    # cmp x21, #6
    mov r12, rax                               # -> .Lnot_ebs
    # op == 6: require out_ptr != 0 && out_len >= 4
    mov edi, 19; call a64_emit_cbz_ph; mov qword ptr [rbp - 168], rax
    mov edi, 0xF100129F; call a64_word_b_lt    # cmp x20, #4
    mov qword ptr [rbp - 176], rax
    mov edi, 0xF90017F3; call a64_word_b       # str x19, [sp, #40] (out_ptr) ; b .Lebs_go
    mov r14, rax
    mov edi, r13d; call a64_patch_b19_here
    mov edi, 0xF90017FF; call a64_emit32       # str xzr, [sp, #40] (no out_ptr)
    mov edi, r14d; call a64_patch_b26_here
    WORDS
    .long 0xF90003FF         # str xzr, [sp, #0] (mapSize=0)
    .long 0xF9000FFF         # str xzr, [sp, #24] (zero upper 32 bits of descVer)
    .long 0x910003E0         # mov x0, sp
    .long 0xAA1F03E1         # mov x1, xzr
    .long 0x910023E2         # add x2, sp, #8 (&mapKey)
    .long 0x910043E3         # add x3, sp, #16 (&descSize)
    .long 0x910063E4         # add x4, sp, #24 (&descVer)
    .long 0xF9401F08         # ldr x8, [x24, #0x38] (GetMemoryMap)
    .long 0xD63F0100         # blr x8
    .long 0xF94003F3         # ldr x19, [sp, #0]
    .long 0x91400673         # add x19, x19, #4096
    .long 0xD2800040         # mov x0, #2 (EfiLoaderData)
    .long 0xAA1303E1         # mov x1, x19
    .long 0x910083E2         # add x2, sp, #32 (&mapBuf)
    .long 0xF9402308         # ldr x8, [x24, #0x40] (AllocatePool)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 80], rax  # err -> done
    WORD_PAIR 0xF94013F4, 0xD2800055  # ldr x20, [sp, #32] (mapBuf) ; mov x21, #2 (attempts)
    mov r13, qword ptr [rip + g_code_len]   # .Lebs_loop:
    WORDS
    .long 0xF90003F3         # str x19, [sp, #0]
    .long 0xF9000FFF         # str xzr, [sp, #24]
    .long 0x910003E0         # mov x0, sp
    .long 0xAA1403E1         # mov x1, x20
    .long 0x910023E2         # add x2, sp, #8
    .long 0x910043E3         # add x3, sp, #16
    .long 0x910063E4         # add x4, sp, #24
    .long 0xF9401F08         # ldr x8, [x24, #0x38] (GetMemoryMap)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 88], rax  # err -> free_fail
    WORD_PAIR 0xAA1603E0, 0xF94007E1  # mov x0, x22 (ImageHandle) ; ldr x1, [sp, #8] (mapKey)
    WORD_PAIR 0xF9407708, 0xD63F0100  # ldr x8, [x24, #0xE8] (ExitBootServices) ; blr x8
    call a64_cbnz_x0; mov r15, rax    # non-zero -> retry
    # ExitBootServices succeeded: clear ConOut & GOP cache, set EXITED = 1
    mov r14, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, r14d; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    WORDS
    .long 0xF900091F         # str xzr, [x8, #16] (UEFI_DATA_CONOUT = 0)
    .long 0xD2800029         # mov x9, #1
    .long 0xF9001109         # str x9,  [x8, #32] (UEFI_DATA_EXITED = 1)
    .long 0xF900151F         # str xzr, [x8, #40] (UEFI_DATA_GOP = 0)
    .long 0xF94017E9         # ldr x9,  [sp, #40] (out_ptr)
    WORDS_END
    mov edi, 9; call a64_emit_cbz_ph; mov r14, rax
    WORDS
    .long 0xF9000134         # str x20, [x9, #0]  (mapBuf, never freed)
    .long 0xF94003EA         # ldr x10, [sp, #0]  (mapSize)
    .long 0xF900052A         # str x10, [x9, #8]
    .long 0xF9400BEA         # ldr x10, [sp, #16] (descSize)
    .long 0xF900092A         # str x10, [x9, #16]
    .long 0xB9401BEA         # ldr w10, [sp, #24] (descVer, zero-extended)
    .long 0xF9000D2A         # str x10, [x9, #24]
    WORDS_END
    mov edi, r14d; call a64_patch_b19_here
    call a64_zero_x0
    call a64_emit_b_ph; mov qword ptr [rbp - 96], rax   # ok -> done (x0 == 0)
    mov edi, r15d; call a64_patch_b19_here
    mov edi, 0xF10006B5; call a64_word_b_ne    # subs x21, x21, #1
    mov r14, rax
    mov edi, r14d; mov rsi, r13; call a64_patch_b19
    # .Lebs_free_fail: free mapBuf and return EFI error status in x0
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 88]; call a64_patch_b19
    WORDS
    .long 0xAA0003F3         # mov x19, x0 (save EFI status)
    .long 0xAA1403E0         # mov x0, x20 (mapBuf)
    .long 0xF9402708         # ldr x8, [x24, #0x48] (FreePool)
    .long 0xD63F0100         # blr x8
    .long 0xAA1303E0         # mov x0, x19
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 104], rax                  # done with x0
    # .Lebs_m1: invalid arg or already exited -> return -1
    mov r15, qword ptr [rip + g_code_len]
    mov rsi, r15
    mov edi, dword ptr [rbp - 168]; call a64_patch_b19
    mov edi, dword ptr [rbp - 176]; call a64_patch_b19
    mov edi, 0x92800000; call a64_word_b       # mov x0, #-1 ; b done
    mov qword ptr [rbp - 192], rax
    mov edi, r12d; call a64_patch_b19_here

    # op == 3: locateProtocol(guidLo=x19, guidHi=x20) -> ptr | 0
    WORDS
    .long 0xF90003F3         # str x19, [sp, #0]
    .long 0xF90007F4         # str x20, [sp, #8]
    .long 0xF9000BFF         # str xzr, [sp, #16]
    .long 0x910003E0         # mov x0, sp
    .long 0xAA1F03E1         # mov x1, xzr
    .long 0x910043E2         # add x2, sp, #16
    .long 0xF940A308         # ldr x8, [x24, #0x140] (LocateProtocol)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 56], rax
    mov edi, 0xF9400BE0; call a64_word_b    # ldr x0, [sp, #16]
    mov qword ptr [rbp - 112], rax

    # .Lno_bs: BootServices unavailable or already exited (op 2 / op 6 -> -1, others -> 0)
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 16];  call a64_patch_b19
    mov edi, dword ptr [rbp - 184]; call a64_patch_b19
    mov edi, 0xF1000ABF; call a64_word_b_eq    # cmp x21, #2 ; b.eq .Lebs_m1
    mov edi, eax; mov rsi, r15; call a64_patch_b19
    mov edi, 0xF1001ABF; call a64_word_b_eq    # cmp x21, #6 ; b.eq .Lebs_m1
    mov edi, eax; mov rsi, r15; call a64_patch_b19

    # .Lzero:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];   call a64_patch_b19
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
    call a64_zero_x0    # mov x0, #0

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 64];  call a64_patch_b26
    mov edi, dword ptr [rbp - 80];  call a64_patch_b19
    mov edi, dword ptr [rbp - 96];  call a64_patch_b26
    mov edi, dword ptr [rbp - 104]; call a64_patch_b26
    mov edi, dword ptr [rbp - 112]; call a64_patch_b26
    mov edi, dword ptr [rbp - 192]; call a64_patch_b26
    mov edi, dword ptr [rbp - 136]; call a64_patch_b26
    mov edi, dword ptr [rbp - 160]; call a64_patch_b26
    WORDS
    .long 0x910103FF         # add sp, sp, #64
    .long 0xA94363F7
    .long 0xA9425BF5
    .long 0xA94153F3
    .long 0xA8C47BFD
    .long 0xD65F03C0         # ret
    WORDS_END

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_time_helper(): __rt_uefi_time(x0=field: 0=Y,1=Mo,2=D,3=H,4=Mi,5=S, 6=atomic all into x1[0..5], x2=len) -> x0
a64_emit_uefi_time_helper:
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
    mov qword ptr [rcx + HELPER_UEFI_TIME * 8], rax

    WORDS
    .long 0xA9BD7BFD         # stp x29, x30, [sp, #-48]!
    .long 0xA90153F3         # stp x19, x20, [sp, #16]
    .long 0xA9025BF5         # stp x21, x22, [sp, #32]
    .long 0xD10083FF         # sub sp, sp, #32
    .long 0xAA0003F3         # mov x19, x0 (field)
    .long 0xAA0103F4         # mov x20, x1 (out_ptr)
    .long 0xAA0203F5         # mov x21, x2 (out_len)
    WORDS_END

    # When field == 6, validate out_ptr != 0 and out_len >= 6
    mov edi, 0xF1001A7F; call a64_word_b_ne # cmp x19, #6 ; b.ne .Lt_go
    mov r12, rax
    mov edi, 20; call a64_emit_cbz_ph; mov qword ptr [rbp - 80], rax
    mov edi, 0xF1001ABF; call a64_word_b_lt # cmp x21, #6 ; b.lt .Lzero
    mov qword ptr [rbp - 88], rax
    mov edi, r12d; call a64_patch_b19_here

    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9400508; call a64_emit32    # ldr x8, [x8, #8] (SystemTable)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xF9402D08; call a64_emit32    # ldr x8, [x8, #0x58] (RuntimeServices)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax

    WORDS
    .long 0xF90003FF         # str xzr, [sp, #0]
    .long 0xF90007FF         # str xzr, [sp, #8]
    .long 0x910003E0         # mov x0, sp (&time)
    .long 0xAA1F03E1         # mov x1, xzr (Capabilities=NULL)
    .long 0xF9400D09         # ldr x9, [x8, #0x18] (GetTime)
    .long 0xD63F0120         # blr x9
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 24], rax

    # op == 6: store [Y, Mo, D, H, Mi, S] atomically into x20[0..5] and return 1
    mov edi, 0xF1001A7F; call a64_word_b_ne # cmp x19, #6 ; b.ne .Lt_single
    mov r12, rax
    WORDS
    .long 0x794003E9         # ldrh w9, [sp, #0]
    .long 0xF9000289         # str x9, [x20, #0]
    .long 0x39400BE9         # ldrb w9, [sp, #2]
    .long 0xF9000689         # str x9, [x20, #8]
    .long 0x39400FE9         # ldrb w9, [sp, #3]
    .long 0xF9000A89         # str x9, [x20, #16]
    .long 0x394013E9         # ldrb w9, [sp, #4]
    .long 0xF9000E89         # str x9, [x20, #24]
    .long 0x394017E9         # ldrb w9, [sp, #5]
    .long 0xF9001289         # str x9, [x20, #32]
    .long 0x39401BE9         # ldrb w9, [sp, #6]
    .long 0xF9001689         # str x9, [x20, #40]
    .long 0xD2800020         # mov x0, #1
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 96], rax
    mov edi, r12d; call a64_patch_b19_here

    mov edi, 0xF100027F; call a64_word_b_ne    # cmp x19, #0
    mov r12, rax
    mov edi, 0x794003E0; call a64_word_b    # ldrh w0, [sp, #0] (Year)
    mov qword ptr [rbp - 32], rax
    mov edi, r12d; call a64_patch_b19_here

    mov edi, 0xF100067F; call a64_word_b_ne    # cmp x19, #1
    mov r12, rax
    mov edi, 0x39400BE0; call a64_word_b    # ldrb w0, [sp, #2] (Month)
    mov qword ptr [rbp - 40], rax
    mov edi, r12d; call a64_patch_b19_here

    mov edi, 0xF1000A7F; call a64_word_b_ne    # cmp x19, #2
    mov r12, rax
    mov edi, 0x39400FE0; call a64_word_b    # ldrb w0, [sp, #3] (Day)
    mov qword ptr [rbp - 48], rax
    mov edi, r12d; call a64_patch_b19_here

    mov edi, 0xF1000E7F; call a64_word_b_ne    # cmp x19, #3
    mov r12, rax
    mov edi, 0x394013E0; call a64_word_b    # ldrb w0, [sp, #4] (Hour)
    mov qword ptr [rbp - 56], rax
    mov edi, r12d; call a64_patch_b19_here

    mov edi, 0xF100127F; call a64_word_b_ne    # cmp x19, #4
    mov r12, rax
    mov edi, 0x394017E0; call a64_word_b    # ldrb w0, [sp, #5] (Minute)
    mov qword ptr [rbp - 64], rax
    mov edi, r12d; call a64_patch_b19_here

    mov edi, 0x39401BE0; call a64_word_b    # ldrb w0, [sp, #6] (Second)
    mov qword ptr [rbp - 72], rax

    # .Lzero:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 80]; call a64_patch_b19
    mov edi, dword ptr [rbp - 88]; call a64_patch_b19
    call a64_zero_x0    # mov x0, #0

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, dword ptr [rbp - 40]; call a64_patch_b26
    mov edi, dword ptr [rbp - 48]; call a64_patch_b26
    mov edi, dword ptr [rbp - 56]; call a64_patch_b26
    mov edi, dword ptr [rbp - 64]; call a64_patch_b26
    mov edi, dword ptr [rbp - 72]; call a64_patch_b26
    mov edi, dword ptr [rbp - 96]; call a64_patch_b26
    WORDS
    .long 0x910083FF         # add sp, sp, #32
    .long 0xA9425BF5         # ldp x21, x22, [sp, #32]
    .long 0xA94153F3         # ldp x19, x20, [sp, #16]
    .long 0xA8C37BFD         # ldp x29, x30, [sp], #48
    .long 0xD65F03C0         # ret
    WORDS_END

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

    # Save x19..x30 (96B) + reserve 2944B stack:
    # [0..15]=GUID, [16]=outPtr, [24]=ioSize, [32]=offset, [64..1087]=path16(1024B), [1088..2111]=infoBuf(1024B), [2112..2879]=utf8Buf(768B)
    WORDS
    .long 0xA9BA7BFD         # stp x29, x30, [sp, #-96]!
    .long 0xA90153F3         # stp x19, x20, [sp, #16]
    .long 0xA9025BF5         # stp x21, x22, [sp, #32]
    .long 0xA90363F7         # stp x23, x24, [sp, #48]
    .long 0xA9046BF9         # stp x25, x26, [sp, #64]
    .long 0xA90573FB         # stp x27, x28, [sp, #80]
    .long 0xD12E03FF         # sub sp, sp, #2944
    .long 0xF90013E4         # str x4, [sp, #32] (offset for op == 6)
    WORDS_END

    WORD_PAIR 0xAA0003F3, 0xAA0103F4  # x19 = path ; x20 = arg1
    WORD_PAIR 0xAA0203F5, 0xAA0303F6  # x21 = arg2 ; x22 = op

    # For op == 3 (listDir), free/zero out_vec upfront
    mov edi, 0xF1000EDF; call a64_word_b_ne    # cmp x22, #3
    mov r12, rax
    call a64_mov_x0_x20    # mov x0, x20 (&out_vec)
    mov edi, HELPER_VEC_FREE; call a64_helper_direct
    mov edi, r12d; call a64_patch_b19_here

    # Load ImageHandle (x26) & BootServices (x23)
    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    WORD_PAIR 0xF940011A, 0xF9400509  # ldr x26, [x8, #0] (ImageHandle) ; ldr x9, [x8, #8] (SystemTable)
    mov edi, 26; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    call a64_cbz_x9; mov qword ptr [rbp - 16], rax
    mov edi, 0xF9403137; call a64_emit32    # ldr x23, [x9, #0x60] (BootServices)
    mov edi, 23; call a64_emit_cbz_ph; mov qword ptr [rbp - 24], rax

    # HandleProtocol(ImageHandle, LOADED_IMAGE_GUID, &li)
    mov rdi, 0x11D295625B1B31A1
    mov rsi, 0x3B7269C9A0003F8E
    call a64_emit_uefi_guid_sp
    WORDS
    .long 0xF9000BFF         # str xzr, [sp, #16]
    .long 0xAA1A03E0         # mov x0, x26 (ImageHandle)
    .long 0x910003E1         # mov x1, sp (&guid)
    .long 0x910043E2         # add x2, sp, #16 (&li)
    .long 0xF9404EE8         # ldr x8, [x23, #0x98] (HandleProtocol)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 32], rax
    mov edi, 0xF9400BE9; call a64_word_cbz_x9    # ldr x9, [sp, #16] (li)
    mov qword ptr [rbp - 40], rax
    mov edi, 0xF9400D3A; call a64_emit32    # ldr x26, [x9, #0x18] (DeviceHandle)
    mov edi, 26; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax

    # HandleProtocol(DeviceHandle, SFS_GUID, &sfs)
    mov rdi, 0x11D26459964E5B22
    mov rsi, 0x3B7269C9A000398E
    call a64_emit_uefi_guid_sp
    WORDS
    .long 0xF9000BFF
    .long 0xAA1A03E0         # mov x0, x26 (DeviceHandle)
    .long 0x910003E1
    .long 0x910043E2
    .long 0xF9404EE8
    .long 0xD63F0100
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 56], rax
    mov edi, 0xF9400BE9; call a64_word_cbz_x9    # ldr x9, [sp, #16] (sfs)
    mov qword ptr [rbp - 64], rax

    # sfs->OpenVolume(sfs, &root)
    WORDS
    .long 0xF9000BFF
    .long 0xAA0903E0         # mov x0, x9 (sfs)
    .long 0x910043E1         # add x1, sp, #16 (&root)
    .long 0xF9400528         # ldr x8, [x9, #8] (OpenVolume)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 72], rax
    mov edi, 0xF9400BF8; call a64_emit32    # ldr x24, [sp, #16] (root)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 80], rax

    # Convert path (x19) to UTF-16LE at [sp+64..1087], '/' -> '\'
    WORDS
    .long 0xAA1303EB         # mov x11, x19
    .long 0x910103E9         # add x9, sp, #64
    .long 0x9110FBEA         # add x10, sp, #1086
    WORDS_END
    mov edi, 1; call a64_emit_uefi_utf8_to_utf16

    # Dispatch op (x22): 1=removeFile, 2=mkdir, 3=listDir, 4=readFileBytes, 6=readFileBytesAt, 0/5=write
    mov edi, 0xF10006DF; call a64_word_b_eq; mov qword ptr [rbp - 88], rax
    mov edi, 0xF1000ADF; call a64_word_b_eq; mov qword ptr [rbp - 96], rax
    mov edi, 0xF1000EDF; call a64_word_b_eq; mov qword ptr [rbp - 104], rax
    mov edi, 0xF10012DF; call a64_word_b_eq; mov qword ptr [rbp - 112], rax
    mov edi, 0xF1001ADF; call a64_word_b_eq; mov qword ptr [rbp - 272], rax

    # --- op 0 (writeFile) & op 5 (writeFileBytes) ---
    mov edi, 0xF10002DF; call a64_word_b_ne    # cmp x22, #0
    mov r12, rax
    # Measure cstr_len(x20) -> x21
    WORD_PAIR 0xD2800009, 0xAA1403EB  # mov x9, #0 ; mov x11, x20
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x3869696A; call a64_word_cbz_x10    # ldrb w10, [x11, x9]
    mov r14, rax
    mov edi, 0x91000529; call a64_word_b_to_r13    # add x9, x9, #1
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xAA0903F5; call a64_emit32    # mov x21, x9
    mov edi, r12d; call a64_patch_b19_here
    # Try Open(READ|WRITE) + Delete existing file for clean truncate
    WORDS
    .long 0xF9000BFF
    .long 0xAA1803E0         # x0 = root
    .long 0x910043E1         # x1 = &file
    .long 0x910103E2         # x2 = path16
    .long 0xD2800063         # x3 = 3 (READ|WRITE)
    .long 0xD2800004         # x4 = 0
    .long 0xF9400708         # ldr x8, [x24, #8] (Open)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov r12, rax
    mov edi, 0xF9400BE0; call a64_word_cbz_x0    # ldr x0, [sp, #16] (file)
    mov r13, rax
    WORD_PAIR 0xF9400C08, 0xD63F0100  # ldr x8, [x0, #0x18] (Delete) ; blr x8
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, r13d; call a64_patch_b19
    # Open(CREATE|WRITE|READ, 0)
    WORD_PAIR 0xF9000BFF, 0xAA1803E0  # x0 = root
    WORD_PAIR 0x910043E1, 0x910103E2  # x1 = &file ; x2 = path16
    mov edi, 3; movabs rsi, 0x8000000000000003; call a64_mov_imm64
    WORD_PAIR 0xD2800004, 0xF9400708  # x4 = 0
    call a64_blr_x8
    call a64_cbnz_x0; mov qword ptr [rbp - 120], rax # close_root_fail
    mov edi, 0xF9400BF9; call a64_emit32    # ldr x25, [sp, #16] (file)
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 128], rax
    mov edi, 0xF9000FF5; call a64_word_cbz_x21    # str x21, [sp, #24] (ioSize = len)
    mov r12, rax
    WORDS
    .long 0xAA1903E0         # x0 = file
    .long 0x910063E1         # x1 = &ioSize
    .long 0xAA1403E2         # x2 = data ptr
    .long 0xF9401728         # ldr x8, [x25, #0x28] (Write)
    .long 0xD63F0100
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 136], rax # close_both_fail
    mov edi, r12d; call a64_patch_b19_here
    WORDS
    .long 0xAA1903E0
    .long 0xF9402B28
    .long 0xD63F0100         # Flush
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 280], rax    # Flush failed -> close_both_fail
    WORDS
    .long 0xAA1903E0
    .long 0xF9400B28
    .long 0xD63F0100         # Close file
    .long 0xAA1803E0
    .long 0xF9400B08
    .long 0xD63F0100         # Close root
    .long 0xF9400FE0         # ldr x0, [sp, #24] (bytes written)
    .long 0xF10002DF         # cmp x22, #0
    WORDS_END
    call a64_b_ne; mov r12, rax
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1 (writeFile -> true)
    mov edi, r12d; call a64_patch_b19_here
    call a64_emit_b_ph; mov qword ptr [rbp - 144], rax

    # --- op 1: removeFile ---
    mov edi, dword ptr [rbp - 88]; call a64_patch_b19_here
    WORDS
    .long 0xF9000BFF
    .long 0xAA1803E0
    .long 0x910043E1
    .long 0x910103E2
    .long 0xD2800063         # READ|WRITE
    .long 0xD2800004
    .long 0xF9400708
    .long 0xD63F0100
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 152], rax
    mov edi, 0xF9400BF9; call a64_emit32
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 160], rax
    WORDS
    .long 0xAA1903E0
    .long 0xF9400F28         # ldr x8, [x25, #0x18] (Delete)
    .long 0xD63F0100
    .long 0xAA0003FA         # mov x26, x0 (status)
    .long 0xAA1803E0
    .long 0xF9400B08
    .long 0xD63F0100
    .long 0xF100035F         # cmp x26, #0
    .long 0x9A9F17E0         # cset x0, eq
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 168], rax

    # --- op 2: mkdir ---
    mov edi, dword ptr [rbp - 96]; call a64_patch_b19_here
    WORD_PAIR 0xF9000BFF, 0xAA1803E0
    WORD_PAIR 0x910043E1, 0x910103E2
    mov edi, 3; movabs rsi, 0x8000000000000003; call a64_mov_imm64
    WORD_PAIR 0xD2800204, 0xF9400708  # mov x4, #0x10 (EFI_FILE_DIRECTORY)
    call a64_blr_x8
    call a64_cbnz_x0; mov qword ptr [rbp - 176], rax
    mov edi, 0xF9400BF9; call a64_emit32
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 184], rax
    WORDS
    .long 0xAA1903E0
    .long 0xF9400B28
    .long 0xD63F0100
    .long 0xAA1803E0
    .long 0xF9400B08
    .long 0xD63F0100
    .long 0xD2800020         # mov x0, #1
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 192], rax

    # --- op 6: readFileBytesAt / op 4: readFileBytes ---
    mov edi, dword ptr [rbp - 272]; call a64_patch_b19_here
    WORD_PAIR 0xF94013E1, 0xF100003F        # ldr x1, [sp, #32] (offset) ; cmp x1, #0
    call a64_b_lt; mov qword ptr [rbp - 288], rax       # negative offset -> close_root_fail
    mov edi, dword ptr [rbp - 112]; call a64_patch_b19_here
    WORDS
    .long 0xF9000BFF
    .long 0xAA1803E0
    .long 0x910043E1
    .long 0x910103E2
    .long 0xD2800023         # READ
    .long 0xD2800004
    .long 0xF9400708
    .long 0xD63F0100
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 200], rax
    mov edi, 0xF9400BF9; call a64_emit32
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 208], rax
    mov edi, 0xF1001ADF; call a64_word_b_ne # cmp x22, #6
    mov r12, rax
    WORDS
    .long 0xAA1903E0         # x0 = file
    .long 0xF94013E1         # ldr x1, [sp, #32] (offset)
    .long 0xF9401F28         # ldr x8, [x25, #0x38] (SetPosition)
    .long 0xD63F0100         # blr x8
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 296], rax    # SetPosition failed -> close_both_fail
    mov edi, r12d; call a64_patch_b19_here
    mov edi, 0xF10002BF; call a64_word_b_lt # cmp x21, #0 (cap < 0)
    mov qword ptr [rbp - 304], rax
    mov edi, 0xF9000FF5; call a64_word_cbz_x21    # str x21, [sp, #24] (cap)
    mov r12, rax
    WORDS
    .long 0xAA1903E0
    .long 0x910063E1
    .long 0xAA1403E2         # x2 = buf ptr
    .long 0xF9401328         # ldr x8, [x25, #0x20] (Read)
    .long 0xD63F0100
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 216], rax # close_both_fail
    mov edi, r12d; call a64_patch_b19_here
    WORDS
    .long 0xAA1903E0
    .long 0xF9400B28
    .long 0xD63F0100
    .long 0xAA1803E0
    .long 0xF9400B08
    .long 0xD63F0100
    .long 0xF9400FE0         # ldr x0, [sp, #24] (bytes read)
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 224], rax

    # --- op 3: listDir ---
    mov edi, dword ptr [rbp - 104]; call a64_patch_b19_here
    WORD_PAIR 0xAA1803F9, 0x794083EB  # mov x25, x24 (dir = root) ; ldrh w11, [sp, #64]
    mov edi, 11; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0x7101717F; call a64_word_b_ne    # cmp w11, #92 ('\')
    mov r13, rax
    mov edi, 0x794087EC; call a64_word_cbz_x12    # ldrh w12, [sp, #66]
    mov r14, rax
    mov edi, r13d; call a64_patch_b19_here
    WORDS
    .long 0xF9000BFF
    .long 0xAA1803E0
    .long 0x910043E1
    .long 0x910103E2
    .long 0xD2800023         # READ
    .long 0xD2800004
    .long 0xF9400708
    .long 0xD63F0100
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 232], rax
    mov edi, 0xF9400BF9; call a64_emit32
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 240], rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    # dir->SetPosition(dir, 0)
    WORD_PAIR 0xAA1903E0, 0xD2800001
    WORD_PAIR 0xF9401F28, 0xD63F0100  # ldr x8, [x25, #0x38] (SetPosition)
    # Read loop
    mov rbx, qword ptr [rip + g_code_len]
    WORDS
    .long 0xD2808009         # mov x9, #1024
    .long 0xF9000FE9         # str x9, [sp, #24]
    .long 0xAA1903E0         # x0 = dir
    .long 0x910063E1         # x1 = &ioSize
    .long 0x911103E2         # x2 = &infoBuf (sp+1088)
    .long 0xF9401328         # ldr x8, [x25, #0x20] (Read)
    .long 0xD63F0100
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 248], rax
    mov edi, 0xF9400FE9; call a64_word_cbz_x9    # ldr x9, [sp, #24] (ioSize)
    mov qword ptr [rbp - 256], rax
    # Check FileName at sp + 1168 (1088 + 0x50)
    WORD_PAIR 0x911243E9, 0x7940012B  # add x9, sp, #1168 ; ldrh w11, [x9, #0]
    mov edi, 11; call a64_emit_cbz_ph; mov edi, eax; mov esi, ebx; call a64_patch_b19
    mov edi, 0x7100B97F; call a64_word_b_ne    # cmp w11, #'.'
    mov r12, rax
    mov edi, 0x7940052C; call a64_emit32    # ldrh w12, [x9, #2]
    mov edi, 12; call a64_emit_cbz_ph; mov edi, eax; mov esi, ebx; call a64_patch_b19 # skip "."
    mov edi, 0x7100B99F; call a64_word_b_ne    # cmp w12, #'.'
    mov r13, rax
    mov edi, 0x7940092C; call a64_emit32    # ldrh w12, [x9, #4]
    mov edi, 12; call a64_emit_cbz_ph; mov edi, eax; mov esi, ebx; call a64_patch_b19 # skip ".."
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, r13d; call a64_patch_b19
    # Decode UTF-16LE [x9] -> UTF-8 at [sp+2112..2879] (768B, joins surrogate pairs)
    WORDS
    .long 0xD280400F         # mov x15, #512 (max units)
    .long 0x912103ED         # add x13, sp, #2112 (dst)
    .long 0x912CFFEE         # add x14, sp, #2879 (limit)
    WORDS_END
    call a64_emit_uefi_utf16_to_utf8
    # Allocate in string arena & push onto out_vec
    mov edi, 0x912103EB; call a64_emit32    # add x11, sp, #2112
    mov edi, 0xCB0B01BA; call a64_emit32    # sub x26, x13, x11 (len)
    mov edi, 0x91000740; call a64_emit32    # add x0, x26, #1
    mov edi, HELPER_STR_ALLOC; call a64_helper_direct
    WORD_PAIR 0xAA0003FB, 0x912103E1  # mov x27, x0 (str ptr) ; add x1, sp, #2112 (src)
    mov edi, 0x91000742; call a64_emit32  # add x2, x26, #1 (copy len)
    call a64_emit_memcpy_x0_x1_x2
    WORD_PAIR 0xAA1403E0, 0xAA1B03E1  # mov x0, x20 (&out_vec) ; mov x1, x27 (str ptr)
    mov edi, 0xD2800102; call a64_emit32  # mov x2, #8
    mov edi, HELPER_VEC_PUSH; call a64_helper_direct
    call a64_emit_b_ph; mov edi, eax; mov esi, ebx; call a64_patch_b26
    # listDir done
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 248]; call a64_patch_b19
    mov edi, dword ptr [rbp - 256]; call a64_patch_b19
    mov edi, 0xEB18033F; call a64_word_b_eq    # cmp x25, x24
    mov r12, rax
    WORD_PAIR 0xAA1903E0, 0xF9400B28
    call a64_blr_x8
    mov edi, r12d; call a64_patch_b19_here
    WORD_PAIR 0xAA1803E0, 0xF9400B08
    WORD_PAIR 0xD63F0100, 0xAA1403E0  # return &out_vec
    call a64_emit_b_ph; mov qword ptr [rbp - 264], rax

    # .Lclose_both_fail:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 136]; call a64_patch_b19
    mov edi, dword ptr [rbp - 216]; call a64_patch_b19
    mov edi, dword ptr [rbp - 280]; call a64_patch_b19
    mov edi, dword ptr [rbp - 296]; call a64_patch_b19
    mov edi, dword ptr [rbp - 304]; call a64_patch_b19
    WORD_PAIR 0xAA1903E0, 0xF9400B28
    call a64_blr_x8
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
    mov edi, dword ptr [rbp - 288]; call a64_patch_b19
    WORD_PAIR 0xAA1803E0, 0xF9400B08
    call a64_blr_x8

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
    WORD_PAIR 0xD2800000, 0xF1000EDF  # mov x0, #0 (false) ; cmp x22, #3
    call a64_b_ne; mov r12, rax
    call a64_mov_x0_x20    # mov x0, x20 (&out_vec)
    call a64_emit_b_ph; mov r13, rax
    mov edi, r12d; call a64_patch_b19_here
    mov edi, 0xF10012DF; call a64_word_b_lo    # cmp x22, #4
    mov r14, rax # b.lo done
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
    WORDS
    .long 0x912E03FF         # add sp, sp, #2944
    .long 0xA94573FB
    .long 0xA9446BF9
    .long 0xA94363F7
    .long 0xA9425BF5
    .long 0xA94153F3
    .long 0xA8C67BFD
    .long 0xD65F03C0         # ret
    WORDS_END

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

    # Save x19..x24, x29, x30 (64B) + reserve 1088B stack:
    # [0..15]=GUID, [16]=dataSize, [24]=poolBuf/sbVal, [32..55]=L"SecureBoot", [64..1087]=name16(1024B)
    WORDS
    .long 0xA9BC7BFD         # stp x29, x30, [sp, #-64]!
    .long 0xA90153F3         # stp x19, x20, [sp, #16]
    .long 0xA9025BF5         # stp x21, x22, [sp, #32]
    .long 0xA90363F7         # stp x23, x24, [sp, #48]
    .long 0xD11103FF         # sub sp, sp, #1088
    WORDS_END

    WORD_PAIR 0xAA0003F3, 0xAA0103F4  # x19 = name ; x20 = arg1
    mov edi, 0xAA0203F5; call a64_emit32  # x21 = op

    mov rbx, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9400509; call a64_word_cbz_x9    # ldr x9, [x8, #8] (SystemTable)
    mov qword ptr [rbp - 8], rax
    WORD_PAIR 0xF9402D36, 0xF9403137  # ldr x22, [x9, #0x58] (RuntimeServices) ; ldr x23, [x9, #0x60] (BootServices)
    mov edi, 22; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax

    # op == 3: secureBoot()
    mov edi, 0xF1000EBF; call a64_word_b_ne    # cmp x21, #3
    mov r12, rax
    mov rdi, 0x11D293CA8BE4DF61             # EFI_GLOBAL_VARIABLE_GUID
    mov rsi, 0x8C2B0398E0000DAA
    call a64_emit_uefi_guid_sp
    mov edi, 9; movabs rsi, 0x0075006300650053; call a64_mov_imm64 # "Secu"
    mov edi, 0xF90013E9; call a64_emit32    # str x9, [sp, #32]
    mov edi, 9; movabs rsi, 0x006F004200650072; call a64_mov_imm64 # "reBo"
    mov edi, 0xF90017E9; call a64_emit32    # str x9, [sp, #40]
    mov edi, 9; movabs rsi, 0x000000000074006F; call a64_mov_imm64 # "ot\0\0"
    WORD_PAIR 0xF9001BE9, 0xD2800029  # str x9, [sp, #48] ; mov x9, #1
    WORD_PAIR 0xF9000BE9, 0xF9000FFF  # str x9, [sp, #16] (dataSize=1) ; str xzr, [sp, #24] (sbVal=0)
    mov edi, 0x910083E0; call a64_emit32    # add x0, sp, #32 (L"SecureBoot")
    WORDS
    .long 0x910003E1         # mov x1, sp (&EFI_GLOBAL_VARIABLE_GUID)
    .long 0xD2800002         # mov x2, #0
    .long 0x910043E3         # add x3, sp, #16 (&dataSize)
    .long 0x910063E4         # add x4, sp, #24 (&sbVal)
    .long 0xF94026C8         # ldr x8, [x22, #0x48] (GetVariable)
    .long 0xD63F0100
    WORDS_END
    call a64_cbnz_x0; mov qword ptr [rbp - 24], rax
    WORD_PAIR 0x394063E9, 0x7100053F  # ldrb w9, [sp, #24] ; cmp w9, #1
    mov edi, 0x9A9F17E0; call a64_word_b  # cset x0, eq
    mov qword ptr [rbp - 32], rax
    mov edi, r12d; call a64_patch_b19_here

    # Convert name (x19) to UTF-16LE at [sp+64..1087] & put LUMA_VAR_GUID at [sp+0..15]
    mov rdi, 0x464955454C756D61
    mov rsi, 0x3156414D554C108A
    call a64_emit_uefi_guid_sp
    WORDS
    .long 0xAA1303EB         # mov x11, x19
    .long 0x910103E9         # add x9, sp, #64
    .long 0x9110FBEA         # add x10, sp, #1086
    WORDS_END
    xor edi, edi; call a64_emit_uefi_utf8_to_utf16

    # op == 0: getVar (allocates in string arena, works even post-EBS if fits in BSS slab)
    mov edi, 0xF10002BF; call a64_word_b_ne    # cmp x21, #0
    mov r12, rax
    WORDS
    .long 0xF9000BFF         # str xzr, [sp, #16] (dataSize=0)
    .long 0x910103E0         # add x0, sp, #64 (name16)
    .long 0x910003E1         # mov x1, sp (&LUMA_GUID)
    .long 0xD2800002         # x2 = NULL
    .long 0x910043E3         # add x3, sp, #16 (&dataSize)
    .long 0xD2800004         # x4 = NULL
    .long 0xF94026C8         # ldr x8, [x22, #0x48] (GetVariable)
    .long 0xD63F0100
    WORDS_END
    call a64_cbz_x0; mov r13, rax
    mov edi, 9; movabs rsi, 0x8000000000000005; call a64_mov_imm64 # EFI_BUFFER_TOO_SMALL
    mov edi, 0xEB09001F; call a64_word_b_ne    # cmp x0, x9
    mov qword ptr [rbp - 48], rax
    mov edi, r13d; call a64_patch_b19_here
    mov edi, 0xF9400BF8; call a64_emit32    # ldr x24, [sp, #16] (dataSize)
    mov edi, 0xF100031F; call a64_word_b_lt # cmp x24, #0 ; b.lt fail
    mov qword ptr [rbp - 56], rax
    mov edi, 0x91000700; call a64_emit32    # add x0, x24, #1
    mov edi, HELPER_UEFI_TRY_ALLOC; call a64_helper_direct
    call a64_cbz_x0; mov qword ptr [rbp - 64], rax
    mov edi, 0xAA0003F8; call a64_emit32    # mov x24, x0 (arena buf)
    mov edi, 0xF9400BE9; call a64_word_cbz_x9    # ldr x9, [sp, #16] (dataSize)
    mov r13, rax
    WORDS
    .long 0x910103E0
    .long 0x910003E1
    .long 0xD2800002
    .long 0x910043E3
    .long 0xAA1803E4         # mov x4, x24 (arena buf)
    .long 0xF94026C8         # GetVariable
    .long 0xD63F0100
    WORDS_END
    call a64_cbz_x0; mov r14, rax
    call a64_emit_b_ph; mov qword ptr [rbp - 72], rax # b fail
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    WORDS
    .long 0xF9400BE9         # ldr x9, [sp, #16]
    .long 0x38296B1F         # strb wzr, [x24, x9]
    .long 0xD2800029         # mov x9, #1
    .long 0xF9000289         # str x9, [x20, #0]
    .long 0xF9000698         # str x24, [x20, #8]
    .long 0xAA1403E0         # mov x0, x20 (&out_opt)
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 80], rax
    mov edi, r12d; call a64_patch_b19_here

    # op == 1: setVar
    mov edi, 0xF10006BF; call a64_word_b_ne    # cmp x21, #1
    mov r12, rax
    WORD_PAIR 0xD2800009, 0xAA1403EB  # mov x9, #0 ; mov x11, x20 (val)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x3869696A; call a64_word_cbz_x10    # ldrb w10, [x11, x9]
    mov r14, rax
    mov edi, 0x91000529; call a64_word_b_to_r13    # add x9, x9, #1
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xAA1403E4; call a64_emit32    # mov x4, x20 (Data)
    mov edi, 0xF9000FFF; call a64_emit32    # str xzr, [sp, #24] (1B NUL fallback for "")
    call a64_cbnz_x9; mov r13, rax
    WORD_PAIR 0xD2800029, 0x910063E4  # mov x9, #1 ; add x4, sp, #24
    mov edi, r13d; call a64_patch_b19_here
    WORDS
    .long 0x910103E0         # add x0, sp, #64 (name16)
    .long 0x910003E1         # mov x1, sp (&LUMA_GUID)
    .long 0xD28000E2         # mov x2, #7 (NV|BS|RT)
    .long 0xAA0903E3         # mov x3, x9 (DataSize)
    .long 0xF9402EC8         # ldr x8, [x22, #0x58] (SetVariable)
    .long 0xD63F0100
    .long 0xF100001F
    .long 0x9A9F17E0         # cset x0, eq
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 88], rax
    mov edi, r12d; call a64_patch_b19_here

    # op == 2: deleteVar
    WORDS
    .long 0x910103E0         # name16
    .long 0x910003E1         # &LUMA_GUID
    .long 0xD2800002         # Attributes=0
    .long 0xD2800003         # DataSize=0
    .long 0xD2800004         # Data=NULL
    .long 0xF9402EC8         # SetVariable
    .long 0xD63F0100
    .long 0xF100001F
    .long 0x9A9F17E0         # cset x0, eq
    WORDS_END
    call a64_emit_b_ph; mov qword ptr [rbp - 96], rax

    # .Lfail:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, dword ptr [rbp - 72]; call a64_patch_b26
    mov edi, 0xF10002BF; call a64_word_b_ne    # cmp x21, #0
    mov r12, rax
    WORD_PAIR 0xF900029F, 0xF900069F  # str xzr, [x20, #0] ; str xzr, [x20, #8]
    call a64_mov_x0_x20  # return &out_opt
    call a64_emit_b_ph; mov r13, rax
    mov edi, r12d; call a64_patch_b19_here
    call a64_zero_x0    # mov x0, #0

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b26
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, dword ptr [rbp - 80]; call a64_patch_b26
    mov edi, dword ptr [rbp - 88]; call a64_patch_b26
    mov edi, dword ptr [rbp - 96]; call a64_patch_b26
    WORDS
    .long 0x911103FF         # add sp, sp, #1088
    .long 0xA94363F7
    .long 0xA9425BF5
    .long 0xA94153F3
    .long 0xA8C47BFD
    .long 0xD65F03C0         # ret
    WORDS_END

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret
# macOS/FreeBSD: prevent SIGPIPE on closed sockets from terminating the
# application. Apply SO_NOSIGPIPE to each connected descriptor in x0. (#826)
a64_emit_no_sigpipe:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 2f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 1f
2:
    WORD_PAIR 0xA9BF7FE0, 0x52800029  # stp x0, xzr, [sp, #-16]! ; mov w9, #1
    mov edi, 0xB9000BE9; call a64_emit32  # str w9, [sp, #8]
    mov edi, 1; mov esi, 0xFFFF; call a64_mov_imm64
    mov esi, 0x1022
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 3f
    mov esi, 0x800                          # FreeBSD SO_NOSIGPIPE
3:  mov edi, 2; call a64_mov_imm64
    WORD_PAIR 0x910023E3, 0xD2800084  # add x3, sp, #8 ; mov x4, #4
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

