# compiler/backend/arm32/modules/runtime.inc — Linux ARM32 EABI runtime helpers & rodata
# ==============================================================================
# Runtime Helpers (Linux ARM32 EABI svc #0)
# ==============================================================================
# a32_emit_stdout_write(): write-all loop for (r1=buf, r2=len) to stdout (fd=1) (#172)
# Retries short writes, EINTR (-4), and EAGAIN (-11 via SYS_poll=168); exits 1 on write error / 0-byte write.
# Clobbers r0, r1, r2, r3, r7; preserves r4..r6, r8..r11, sp, lr.
a32_emit_stdout_write:
    WORDS
    .long 0xE3520000         # 0x00: cmp r2, #0
    .long 0x0A00001F         # 0x04: beq 0x88 (done)
    .long 0xE3A00001         # 0x08: mov r0, #1 (loop)
    .long 0xE3A07004         # 0x0c: mov r7, #4 (SYS_write)
    .long 0xEF000000         # 0x10: svc #0
    .long 0xE3500000         # 0x14: cmp r0, #0
    .long 0xDA000003         # 0x18: ble 0x2c (err)
    .long 0xE0811000         # 0x1c: add r1, r1, r0
    .long 0xE0522000         # 0x20: subs r2, r2, r0
    .long 0x8AFFFFF7         # 0x24: bhi 0x08 (loop)
    .long 0xEA000016         # 0x28: b 0x88 (done)
    .long 0xE3700004         # 0x2c: cmn r0, #4 (-EINTR)
    .long 0x0AFFFFF4         # 0x30: beq 0x08 (loop)
    .long 0xE370000B         # 0x34: cmn r0, #11 (-EAGAIN)
    .long 0x1A00000F         # 0x38: bne 0x7c (fatal)
    .long 0xE24DD010         # 0x3c: sub sp, sp, #16
    .long 0xE58D1000         # 0x40: str r1, [sp, #0]
    .long 0xE58D2004         # 0x44: str r2, [sp, #4]
    .long 0xE3A00001         # 0x48: mov r0, #1
    .long 0xE58D0008         # 0x4c: str r0, [sp, #8]  (pollfd.fd = 1)
    .long 0xE3A03004         # 0x50: mov r3, #4
    .long 0xE58D300C         # 0x54: str r3, [sp, #12] (pollfd.events = POLLOUT, revents = 0)
    .long 0xE28D0008         # 0x58: add r0, sp, #8
    .long 0xE3A01001         # 0x5c: mov r1, #1
    .long 0xE3E02000         # 0x60: mvn r2, #0        (timeout = -1)
    .long 0xE3A070A8         # 0x64: mov r7, #168      (SYS_poll)
    .long 0xEF000000         # 0x68: svc #0
    .long 0xE59D1000         # 0x6c: ldr r1, [sp, #0]
    .long 0xE59D2004         # 0x70: ldr r2, [sp, #4]
    .long 0xE28DD010         # 0x74: add sp, sp, #16
    .long 0xEAFFFFE2         # 0x78: b 0x08 (loop)
    .long 0xE3A00001         # 0x7c: mov r0, #1        (fatal: exit code 1)
    .long 0xE3A070F8         # 0x80: mov r7, #248      (SYS_exit_group)
    .long 0xEF000000         # 0x84: svc #0
    WORDS_END
    ret

# Z = success, r1 = value or errno, r3 = Result*. Clear upper words.
a32_emit_fs_result:
    WORDS
    .long 0x13A00001         # movne r0, #1
    .long 0xE3A02000         # mov r2, #0
    .long 0xE5830000         # str r0, [r3]
    .long 0xE5832004         # str r2, [r3, #4]
    .long 0xE5831008         # str r1, [r3, #8]
    .long 0xE583200C         # str r2, [r3, #12]
    .long 0xE1A00003         # mov r0, r3
    .long 0xE8BD8080         # pop {r7, pc}
    WORDS_END
    ret

a32_emit_runtime_helpers:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC; jz 1f
    bts rbx, A32_HELPER_DIVMOD64
1:
    bt rbx, HELPER_SB_APPEND; jc 4f
    bt rbx, HELPER_SB_APPEND_BYTE; jc 4f
    bt rbx, HELPER_SB_APPEND_INT; jc 4f
    bt rbx, HELPER_VEC_FREE; jnc 1f
4:
    bts rbx, HELPER_TRAP
1:  bt rbx, HELPER_SB_APPEND_INT; jnc 2f
    bts rbx, A32_HELPER_DIVMOD64
2:  bt rbx, HELPER_SB_APPEND; jnc 3f
    bts rbx, HELPER_STR_LEN
3:  bt rbx, HELPER_I64_TO_STR; jnc 4f
    bts rbx, A32_HELPER_DIVMOD64
    jmp 1f
4:  bt rbx, HELPER_SB_TO_STR; jc 1f
    test ebx, HBIT_STR_CONCAT | HBIT_STR_SLICE; jnz 1f
    bt rbx, HELPER_STR_TRIM; jc 1f
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz 2f
1:  bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_TRAP
    cmp qword ptr [rip + g_bss_size], 65552; jae 2f
    mov qword ptr [rip + g_bss_size], 65552
2:  bt rbx, HELPER_FS_WRITE_FILE; jnc 1f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_FS_RAW_IO
1:  bt rbx, HELPER_PRINT_I64; jc 5f
    bt rbx, HELPER_PRINT_U64; jnc 6f
5:  bts rbx, A32_HELPER_DIVMOD64
6:  bt rbx, A32_HELPER_MUL64; jc 7f
    bt rbx, A32_HELPER_DIVMOD64; jnc 8f
7:  bts rbx, HELPER_TRAP
8:  mov qword ptr [rip + g_used_helpers], rbx
    lea r12, [rip + g_helper_offs]

    # --- A32_HELPER_DIVMOD: Universal ARM32 32-bit divmod(r0=num, r1=den, r2=is_unsigned) -> r0=quot, r1=rem ---
    bt rbx, A32_HELPER_DIVMOD; jnc .La32h_mul64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + A32_HELPER_DIVMOD * 8], rax
    # push {r4, r5, r6, lr} (0xE92D4070)
    WORD_PAIR 0xE92D4070, 0xE3A04000  # r4 = q_neg = 0
    WORD_PAIR 0xE3A05000, 0xE3520000  # r5 = r_neg = 0 ; cmp r2, #0 (unsigned?)
    call a32_b_ne; push rax    # [1] unsigned -> skip sign
    WORDS
    .long 0xE3500000         # cmp r0, #0
    .long 0xB2600000         # rsblt r0, r0, #0
    .long 0xB2244001         # eorlt r4, r4, #1
    .long 0xB3A05001         # movlt r5, #1
    .long 0xE3510000         # cmp r1, #0
    .long 0xB2611000         # rsblt r1, r1, #0
    .long 0xB2244001         # eorlt r4, r4, #1
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1]
    # Binary restoring unsigned division with O(1) early-exit & branchless leading-zero skip (ARMv4/5/6/7 safe!)
    WORD_PAIR 0xE1500001, 0x33A02000  # cmp r0, r1 ; movlo r2, #0
    mov edi, 0x31A03000; call a32_emit32  # movlo r3, r0
    mov edi, 3; call a32_emit_b_ph; push rax        # [2] blo done
    WORD_PAIR 0x03A02001, 0x03A03000  # moveq r2, #1 ; moveq r3, #0
    call a32_b_eq; push rax    # [3] beq done
    WORDS
    .long 0xE3A02000         # r2 = 0 (quot)
    .long 0xE3A06020         # r6 = 32
    # Branchless leading-zero skip (4-bit granularity): cuts 32 iters -> 4..8 iters on small/medium ints!
    .long 0xE1A03820         # mov r3, r0, lsr #16
    .long 0xE3530000         # cmp r3, #0
    .long 0x01A00800         # moveq r0, r0, lsl #16
    .long 0x02466010         # subeq r6, r6, #16
    .long 0xE1A03C20         # mov r3, r0, lsr #24
    .long 0xE3530000         # cmp r3, #0
    .long 0x01A00400         # moveq r0, r0, lsl #8
    .long 0x02466008         # subeq r6, r6, #8
    .long 0xE1A03E20         # mov r3, r0, lsr #28
    .long 0xE3530000         # cmp r3, #0
    .long 0x01A00200         # moveq r0, r0, lsl #4
    .long 0x02466004         # subeq r6, r6, #4
    .long 0xE3A03000         # r3 = 0 (rem)
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    .long 0xE1B00080         # lsls r0, r0, #1 (C = top bit of num)
    .long 0xE0A33003         # adc r3, r3, r3 (rem = (rem<<1) | C)
    .long 0xE1A02082         # lsl r2, r2, #1
    .long 0xE1530001         # cmp r3, r1
    .long 0x20433001         # subhs r3, r3, r1
    .long 0x22822001         # addhs r2, r2, #1
    .long 0xE2566001         # subs r6, r6, #1
    WORDS_END
    call a32_b_ne
    call a32_patch_b_r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [3]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [2]
    WORDS
    .long 0xE1A00002         # r0 = quot
    .long 0xE1A01003         # r1 = rem
    .long 0xE3540000         # cmp r4, #0
    .long 0x12600000         # rsbne r0, r0, #0
    .long 0xE3550000         # cmp r5, #0
    .long 0x12611000         # rsbne r1, r1, #0
    .long 0xE8BD8070         # pop {r4, r5, r6, pc}
    WORDS_END

    # --- A32_HELPER_MUL64(r1:r0=a, r3:r2=b, r12=mode: 0=signed,1=unsigned,2=wrap,bit3=saturate) -> r1:r0 ---
.La32h_mul64:
    bt rbx, A32_HELPER_MUL64; jnc .La32h_divmod64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + A32_HELPER_MUL64 * 8], rax
    WORD_PAIR 0xE92D41F0, 0xE1A0800C  # push {r4, r5, r6, r7, r8, lr} ; mov r8, r12 (mode)
    mov edi, 0xE3180003; call a32_word_b_ne  # tst r8, #3 (signed?)
    push rax    # [1] not signed
    WORD_PAIR 0xE0217003, 0xE3510000  # eor r7, r1, r3 (bit31 = sign) ; cmp r1, #0
    mov edi, CC_GE; call a32_emit_b_ph; push rax
    WORD_PAIR 0xE2700000, 0xE2E11000  # rsbs r0, r0, #0 ; rsc r1, r1, #0
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3530000; call a32_word_b_ge            # cmp r3, #0
    push rax
    WORD_PAIR 0xE2722000, 0xE2E33000  # rsbs r2, r2, #0 ; rsc r3, r3, #0
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    # Mark signed mode via bit 0=0, bit 1=0, bit 31=neg_sign, bit 2=1 (signed flag)
    WORD_PAIR 0xE2077102, 0xE1888007  # and r7, r7, #0x80000000 ; orr r8, r8, r7
    mov edi, 0xE3888004; call a32_emit32  # orr r8, r8, #4 (signed flag)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1]
    # Unsigned 64x64 -> lo64 in r5:r4, overflow-nonzero flag in r7
    WORDS
    .long 0xE0854290         # umull r4, r5, r0, r2
    .long 0xE0876390         # umull r6, r7, r0, r3
    .long 0xE0955006         # adds r5, r5, r6
    .long 0xE2A77000         # adc r7, r7, #0
    .long 0xE08C6291         # umull r6, r12, r1, r2
    .long 0xE0955006         # adds r5, r5, r6
    .long 0xE2ACC000         # adc r12, r12, #0
    .long 0xE187700C         # orr r7, r7, r12
    .long 0xE3510000         # cmp r1, #0
    .long 0x11877003         # orrne r7, r7, r3
    # Wrapping (r8 == 2)?
    .long 0xE3580002         # cmp r8, #2
    WORDS_END
    call a32_b_eq; push rax    # [2] wrap done
    # Checked (unsigned r8==1 or signed r8&4): trap if r7 != 0
    mov edi, 0xE3570000; call a32_word_b_ne            # cmp r7, #0
    push rax    # [3] trap
    mov edi, 0xE3180004; call a32_word_b_eq            # tst r8, #4 (signed?)
    push rax    # [4] unsigned done
    # Signed: check neg_sign (bit 31 of r8)
    mov edi, 0xE3580000; call a32_word_b_mi            # cmp r8, #0
    push rax    # [5] negative result
    # Positive signed result: r5 must be < 0x80000000 (non-negative)
    mov edi, 0xE3550000; call a32_word_b_mi            # cmp r5, #0
    push rax    # [6] trap
    call a32_b_al; push rax    # [7] done
    # [5] Negative signed result: negate r5:r4; valid iff r5 < 0 || (r4|r5) == 0
    pop r15                                         # [7]
    pop r14                                         # [6]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [5]
    WORD_PAIR 0xE2744000, 0xE2E55000  # rsbs r4, r4, #0 ; rsc r5, r5, #0
    mov edi, 0xE3550000; call a32_word_b_mi  # cmp r5, #0
    push rax    # [8] done
    mov edi, 0xE194C005; call a32_word_b_eq            # orrs r12, r4, r5
    push rax    # [9] done (0)
    # Trap path
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [6]
    mov rax, qword ptr [rsp + 24]                   # [3] (under [9],[8],[4])
    mov edi, eax; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3180008; call a32_word_b_ne            # tst r8, #8
    push rax
    mov edi, 0xE3A00000; call a32_emit32            # mov r0, #0
    mov edi, HELPER_TRAP; call a32_emit_bl_helper
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORD_PAIR 0xE1E04FC8, 0xE2245102  # mvn r4, r8, asr #31 ; eor r5, r4, #0x80000000
    WORD_PAIR 0xE3180001, 0x13E05000  # tst r8, #1 (unsigned?) ; mvnne r5, #0
    # Done
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [9]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [8]
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [7]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [4]
    pop rdi                                         # discard [3] (already patched)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [2]
    WORD_PAIR 0xE1A00004, 0xE1A01005  # mov r0, r4 ; mov r1, r5
    mov edi, 0xE8BD81F0; call a32_emit32  # pop {r4, r5, r6, r7, r8, pc}

    # --- A32_HELPER_DIVMOD64(r1:r0=a, r3:r2=b, r12=flags) -> r1:r0=q/r (also r3:r2=urem when quot) ---
    # flags: bit0=unsigned, bit1=want_rem, bit2=no_ovf
.La32h_divmod64:
    bt rbx, A32_HELPER_DIVMOD64; jnc .La32h_sh64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + A32_HELPER_DIVMOD64 * 8], rax
    WORD_PAIR 0xE92D47F0, 0xE1A0800C  # push {r4, r5, r6, r7, r8, r9, r10, lr} ; mov r8, r12 (flags)
    mov edi, 0xE1924003; call a32_word_b_eq  # orrs r4, r2, r3
    mov r14, rax # [trap1: div0]
    WORD_PAIR 0xE3A09000, 0xE3A0A000  # r9 = q_neg = 0 ; r10 = r_neg = 0
    mov edi, 0xE3180001; call a32_word_b_ne  # tst r8, #1 (unsigned?)
    push rax    # [1] unsigned
    # Signed: check i64.MIN / -1 when !(flags & 6)
    mov edi, 0xE3180006; call a32_word_b_ne            # tst r8, #6
    push rax    # [1b] skip min check
    WORD_PAIR 0xE3500000, 0x03510102  # cmp r0, #0 ; cmpeq r1, #0x80000000
    WORD_PAIR 0x03720001, 0x03730001  # cmneq r2, #1 ; cmneq r3, #1
    call a32_b_eq; mov r15, rax # [trap2: min/-1]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1b]
    # Negate a if negative
    mov edi, 0xE3510000; call a32_word_b_ge            # cmp r1, #0
    push rax
    WORD_PAIR 0xE2700000, 0xE2E11000  # rsbs r0, r0, #0 ; rsc r1, r1, #0
    WORD_PAIR 0xE2299001, 0xE3A0A001  # eor r9, r9, #1 ; mov r10, #1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    # Negate b if negative
    mov edi, 0xE3530000; call a32_word_b_ge            # cmp r3, #0
    push rax
    WORD_PAIR 0xE2722000, 0xE2E33000  # rsbs r2, r2, #0 ; rsc r3, r3, #0
    mov edi, 0xE2299001; call a32_emit32  # eor r9, r9, #1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1]
    # Unsigned 64-step restoring division: r5:r4 = rem, r1:r0 = dividend->quot
    WORD_PAIR 0xE3A04000, 0xE3A05000  # mov r4, #0 ; mov r5, #0
    mov edi, 0xE3A07040; call a32_emit32  # mov r7, #64
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    .long 0xE0900000         # adds r0, r0, r0
    .long 0xE0B11001         # adcs r1, r1, r1
    .long 0xE0B44004         # adcs r4, r4, r4
    .long 0xE0B55005         # adcs r5, r5, r5
    .long 0xE3A06000         # mov r6, #0
    .long 0xE2A66000         # adc r6, r6, #0
    .long 0xE054C002         # subs r12, r4, r2
    .long 0xE0D5C003         # sbcs r12, r5, r3
    .long 0xE2D6C000         # sbcs r12, r6, #0
    WORDS_END
    mov edi, CC_CC; call a32_emit_b_ph; push rax    # skip if rem < b
    WORD_PAIR 0xE0544002, 0xE0C55003  # subs r4, r4, r2 ; sbc r5, r5, r3
    mov edi, 0xE3800001; call a32_emit32  # orr r0, r0, #1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE2577001; call a32_word_b_ne            # subs r7, r7, #1
    call a32_patch_b_r13
    # Select quot vs rem
    mov edi, 0xE3180002; call a32_word_b_ne            # tst r8, #2 (want_rem?)
    push rax    # [2] want_rem
    # Return quot in r1:r0 and unsigned rem in r3:r2
    WORD_PAIR 0xE1A02004, 0xE1A03005  # mov r2, r4 ; mov r3, r5
    mov edi, 0xE3590000; call a32_word_b_eq  # cmp r9, #0
    push rax    # [3] done
    WORD_PAIR 0xE2700000, 0xE2E11000  # rsbs r0, r0, #0 ; rsc r1, r1, #0
    call a32_b_al; push rax    # [4] done
    # [2] want_rem
    pop r13                                         # [4]
    pop rax; push rax                               # keep [3]
    mov rdi, qword ptr [rsp + 8]                    # [2]
    mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORD_PAIR 0xE1A00004, 0xE1A01005  # mov r0, r4 ; mov r1, r5
    mov edi, 0xE35A0000; call a32_word_b_eq  # cmp r10, #0
    push rax    # [5] done
    WORD_PAIR 0xE2700000, 0xE2E11000  # rsbs r0, r0, #0 ; rsc r1, r1, #0
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [5]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [3]
    pop rdi                                         # discard [2]
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [4]
    mov edi, 0xE8BD87F0; call a32_emit32            # pop {r4..r10, pc}
    # Trap target for div0 and i64.MIN / -1
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3A00000; call a32_emit32            # mov r0, #0
    mov edi, HELPER_TRAP; call a32_emit_bl_helper

    # --- A32_HELPER_SH64(r1:r0=val, r2=cnt 0..63, r12=mode: 0=shl,1=sar,2=shr) -> r1:r0 ---
.La32h_sh64:
    bt rbx, A32_HELPER_SH64; jnc .La32h_pnl
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + A32_HELPER_SH64 * 8], rax
    WORD_PAIR 0xE3520000, 0x012FFF1E  # cmp r2, #0 ; bxeq lr
    mov edi, 0xE35C0000; call a32_word_b_ne  # cmp r12, #0 (shl?)
    push rax    # [1] not shl
    mov edi, 0xE2723020; call a32_word_b_le            # rsbs r3, r2, #32
    push rax    # cnt >= 32
    WORD_PAIR 0xE1A01211, 0xE1811330  # lsl r1, r1, r2 ; orr r1, r1, r0, lsr r3
    WORD_PAIR 0xE1A00210, 0xE12FFF1E  # lsl r0, r0, r2 ; bx lr
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORD_PAIR 0xE2423020, 0xE1A01310  # sub r3, r2, #32 ; lsl r1, r0, r3
    WORD_PAIR 0xE3A00000, 0xE12FFF1E  # mov r0, #0 ; bx lr
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1]
    mov edi, 0xE35C0002; call a32_word_b_ne            # cmp r12, #2 (unsigned shr?)
    push rax    # [2] signed sar
    mov edi, 0xE2723020; call a32_word_b_le            # rsbs r3, r2, #32
    push rax
    WORD_PAIR 0xE1A00230, 0xE1800311  # lsr r0, r0, r2 ; orr r0, r0, r1, lsl r3
    WORD_PAIR 0xE1A01231, 0xE12FFF1E  # lsr r1, r1, r2 ; bx lr
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORD_PAIR 0xE2423020, 0xE1A00331  # sub r3, r2, #32 ; lsr r0, r1, r3
    WORD_PAIR 0xE3A01000, 0xE12FFF1E  # mov r1, #0 ; bx lr
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [2]
    # signed sar
    mov edi, 0xE2723020; call a32_word_b_le            # rsbs r3, r2, #32
    push rax
    WORD_PAIR 0xE1A00230, 0xE1800311  # lsr r0, r0, r2 ; orr r0, r0, r1, lsl r3
    WORD_PAIR 0xE1A01251, 0xE12FFF1E  # asr r1, r1, r2 ; bx lr
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORD_PAIR 0xE2423020, 0xE1A00351  # sub r3, r2, #32 ; asr r0, r1, r3
    WORD_PAIR 0xE1A01FC1, 0xE12FFF1E  # asr r1, r1, #31 ; bx lr

    # --- HELPER_PRINT_NL ---
.La32h_pnl:
    bt rbx, HELPER_PRINT_NL; jnc .La32h_pstr
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    WORD_PAIR 0xE92D4080, 0xE3A0000A  # push {r7, lr} ; mov r0, #10
    xor edi, edi; call a32_push
    WORD_PAIR 0xE1A0100D, 0xE3A02001  # mov r1, sp ; mov r2, #1
    call a32_emit_stdout_write
    WORD_PAIR 0xE28DD004, 0xE8BD8080  # add sp, sp, #4 ; pop {r7, pc}

    # --- HELPER_PRINT_STR (r0 = cstr) ---
.La32h_pstr:
    bt rbx, HELPER_PRINT_STR; jnc .La32h_pint
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    WORD_PAIR 0xE92D4080, 0xE1A01000  # push {r7, lr} ; r1 = ptr
    mov edi, 0xE3A02000; call a32_emit32  # r2 = len = 0
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0xE7D13002, 0xE3530000  # ldrb r3, [r1, r2]
    call a32_b_eq; push rax
    mov edi, 0xE2822001; call a32_word_b_al
    call a32_patch_b_r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    call a32_emit_stdout_write
    mov edi, 0xE8BD8080; call a32_emit32

    # --- HELPER_PRINT_I64 & HELPER_PRINT_U64 (r1:r0 = 64-bit integer) ---
.La32h_pint:
    bt rbx, HELPER_PRINT_I64; jc 1f
    bt rbx, HELPER_PRINT_U64; jnc .La32h_pbool
1:  bt rbx, HELPER_PRINT_I64; jnc 2f
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    mov edi, 0xE3A02000; call a32_emit32            # mov r2, #0 (signed)
    bt rbx, HELPER_PRINT_U64; jnc 3f
    call a32_b_al; push rax
2:  mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_U64 * 8], rax
    mov edi, 0xE3A02001; call a32_emit32            # mov r2, #1 (unsigned)
    bt rbx, HELPER_PRINT_I64; jnc 3f
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
3:
    WORDS
    .long 0xE92D40F0         # push {r4, r5, r6, r7, lr}
    .long 0xE24DD020         # sub sp, sp, #32
    .long 0xE28D4020         # r4 = sp + 32 (cursor)
    .long 0xE3A05000         # r5 = neg = 0
    .long 0xE3520000         # cmp r2, #0 (signed?)
    WORDS_END
    call a32_b_ne; push rax
    mov edi, 0xE3510000; call a32_word_b_ge            # cmp r1, #0
    push rax
    WORD_PAIR 0xE2700000, 0xE2E11000  # rsbs r0, r0, #0 ; rsc r1, r1, #0
    mov edi, 0xE3A05001; call a32_emit32  # mov r5, #1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0xE3A0200A, 0xE3A03000  # r2 = 10 ; r3 = 0
    mov edi, 0xE3A0C001; call a32_emit32  # r12 = 1 (unsigned quot, rem in r3:r2)
    mov edi, A32_HELPER_DIVMOD64; call a32_emit_bl_helper
    WORD_PAIR 0xE2822030, 0xE5642001  # add r2, r2, #'0' ; strb r2, [r4, #-1]!
    mov edi, 0xE190C001; call a32_word_b_ne  # orrs r12, r0, r1
    call a32_patch_b_r13
    mov edi, 0xE3550000; call a32_word_b_eq
    push rax
    WORD_PAIR 0xE3A0102D, 0xE5641001  # '-' ; strb r1, [r4, #-1]!
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORDS
    .long 0xE28D2020         # r2 = sp + 32
    .long 0xE0422004         # r2 = len = (sp+32) - r4
    .long 0xE1A01004         # r1 = r4
    WORDS_END
    call a32_emit_stdout_write
    WORD_PAIR 0xE28DD020, 0xE8BD80F0

    # --- HELPER_PRINT_BOOL (r0 = b) ---
.La32h_pbool:
    bt rbx, HELPER_PRINT_BOOL; jnc .La32h_trap
    lea rdi, [rip + .La32_s_true];  mov esi, 4; call a32_add_rodata; mov r13d, eax
    lea rdi, [rip + .La32_s_false]; mov esi, 5; call a32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    WORD_PAIR 0xE92D4080, 0xE3500000
    call a32_b_eq; push rax
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, r13d; call a32_mov_abs
    mov edi, 0xE3A02004; call a32_word_b_al
    mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, r14d; call a32_mov_abs
    mov edi, 0xE3A02005; call a32_emit32
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    call a32_emit_stdout_write
    mov edi, 0xE8BD8080; call a32_emit32

    # --- HELPER_TRAP ---
.La32h_trap:
    bt rbx, HELPER_TRAP; jnc .La32h_streq
    lea rdi, [rip + .La32_s_trap]; mov esi, 14; call a32_add_rodata; mov r13d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_TRAP * 8], rax
    mov edi, 0xE3A00002; call a32_emit32            # stderr
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, r13d; call a32_mov_abs
    WORDS
    .long 0xE3A0200E         # len = 14
    .long 0xE3A07004
    .long 0xEF000000
    .long 0xE3A00065         # exit 101
    .long 0xE3A070F8
    .long 0xEF000000
    WORDS_END

    # --- HELPER_STR_EQ (r0 = s1, r1 = s2) -> r0 (0/1) ---
.La32h_streq:
    bt rbx, HELPER_STR_EQ; jnc .La32h_ends
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0xE4D02001, 0xE4D13001  # ldrb r2, [r0], #1 ; ldrb r3, [r1], #1
    mov edi, 0xE1520003; call a32_word_b_ne  # cmp r2, r3
    push rax
    mov edi, 0xE3520000; call a32_word_b_ne
    call a32_patch_b_r13
    WORD_PAIR 0xE3A00001, 0xE12FFF1E  # bx lr
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORD_PAIR 0xE3A00000, 0xE12FFF1E

    # A suffix must fit before we can align it. Check both strings while
    # counting its bytes, then advance the receiver until the ends match.
.La32h_ends:
    bt rbx, HELPER_STR_ENDS; jc .La32h_align
    bt rbx, HELPER_STR_STARTS; jc .La32h_starts
    jmp .La32h_slen
.La32h_align:
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_ENDS * 8], rax
    mov edi, 0xE3A02000; call a32_emit32            # mov r2, #0
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0xE7D13002, 0xE3530000  # ldrb r3, [r1, r2] ; cmp r3, #0
    call a32_b_eq; push rax
    WORDS
    .long 0xE7D03002         # ldrb r3, [r0, r2]
    .long 0xE3530000
    .long 0x03A00000         # moveq r0, #0
    .long 0x012FFF1E         # bxeq lr
    .long 0xE2822001         # add r2, r2, #1
    WORDS_END
    call a32_b_al; call a32_patch_b_r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0xE7D03002, 0xE3530000  # ldrb r3, [r0, r2]
    mov edi, 0x12800001; call a32_word_b_ne  # addne r0, r0, #1
    call a32_patch_b_r13

    # Both paths compare bytes up to the pattern's terminator.
.La32h_starts:
    mov r13, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_STARTS * 8], r13
    WORDS
    .long 0xE4D13001         # ldrb r3, [r1], #1
    .long 0xE3530000
    .long 0x03A00001         # moveq r0, #1
    .long 0x012FFF1E         # bxeq lr
    .long 0xE4D02001         # ldrb r2, [r0], #1
    .long 0xE1520003         # cmp r2, r3
    WORDS_END
    call a32_b_eq; call a32_patch_b_r13
    WORD_PAIR 0xE3A00000, 0xE12FFF1E  # mov r0, #0 ; bx lr

    # --- HELPER_STR_LEN (r0 = s) -> r0 ---
.La32h_slen:
    bt rbx, HELPER_STR_LEN; jnc .La32h_builder
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_LEN * 8], rax
    WORD_PAIR 0xE1A01000, 0xE3A00000  # r1 = s ; r0 = 0
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0xE7D12000, 0xE3520000  # ldrb r2, [r1, r0]
    call a32_b_eq; push rax
    mov edi, 0xE2800001; call a32_word_b_al
    call a32_patch_b_r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORD_PAIR 0xE3A01000, 0xE12FFF1E  # mov r1, #0 (i64 hi)

    # Builders own separate mappings. They can live across an arena rewind.
.La32h_builder:
    bt rbx, HELPER_VEC_FREE; jnc .La32h_sb_append
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_VEC_FREE * 8], rax
    WORDS
    .long 0xE92D4080         # push {r7, lr}
    .long 0xE5901010         # ldr r1, [r0, #16]
    .long 0xE5900000         # ldr r0, [r0]
    .long 0xE3500000         # cmp r0, #0
    .long 0x08BD8080         # popeq {r7, pc}
    .long 0xE3A0705B         # mov r7, #91
    .long 0xEF000000         # svc #0
    .long 0xE3500000         # cmp r0, #0
    WORDS_END
    call a32_b_ne
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE8BD8080; call a32_emit32            # pop {r7, pc}

.La32h_sb_append:
    bt rbx, HELPER_SB_APPEND; jnc .La32h_sb_byte
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_APPEND * 8], rax
    WORD_PAIR 0xE92D4007, 0xE1A00001  # push {r0, r1, r2, lr} ; mov r0, r1
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper
    WORD_PAIR 0xE1A02000, 0xE8BD0003  # mov r2, r0 ; pop {r0, r1}
    mov edi, HELPER_VEC_PUSH; call a32_emit_bl_helper
    mov edi, 0xE8BD8004; call a32_emit32            # pop {r2, pc}

.La32h_sb_byte:
    bt rbx, HELPER_SB_APPEND_BYTE; jnc .La32h_sb_int
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_APPEND_BYTE * 8], rax
    WORD_PAIR 0xE92D4002, 0xE1A0100D  # push {r1, lr} ; mov r1, sp
    mov edi, 0xE3A02001; call a32_emit32  # mov r2, #1
    mov edi, HELPER_VEC_PUSH; call a32_emit_bl_helper
    mov edi, 0xE8BD8002; call a32_emit32            # pop {r1, pc}

    # appendInt(r0=sb, r3:r2=val) and toString(r1:r0=val, r2=unsigned) share 64-bit decimal conversion.
    # r6 holds the builder address or zero for an immutable arena result.
.La32h_sb_int:
    bt rbx, HELPER_SB_APPEND_INT; jnc .La32h_i2s
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_APPEND_INT * 8], rax
    WORDS
    .long 0xE92D4070         # push {r4, r5, r6, lr}
    .long 0xE1A06000         # mov r6, r0
    .long 0xE1A00002         # mov r0, r2 (val lo)
    .long 0xE1A01003         # mov r1, r3 (val hi)
    .long 0xE3A02000         # mov r2, #0 (signed)
    WORDS_END
    bt rbx, HELPER_I64_TO_STR; jnc .La32h_decimal
    call a32_b_al; push rax
.La32h_i2s:
    bt rbx, HELPER_I64_TO_STR; jnc .La32h_sb_write
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_I64_TO_STR * 8], rax
    WORD_PAIR 0xE92D4070, 0xE3A06000  # push {r4, r5, r6, lr} ; mov r6, #0
    bt rbx, HELPER_SB_APPEND_INT; jnc .La32h_decimal
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
.La32h_decimal:
    WORD_PAIR 0xE24DD020, 0xE28D4020  # sub sp, sp, #32 ; add r4, sp, #32
    WORD_PAIR 0xE3A05000, 0xE3520000  # mov r5, #0 (neg) ; cmp r2, #0 (signed?)
    call a32_b_ne; push rax
    mov edi, 0xE3510000; call a32_word_b_ge            # cmp r1, #0
    push rax
    WORD_PAIR 0xE2700000, 0xE2E11000  # rsbs r0, r0, #0 ; rsc r1, r1, #0
    mov edi, 0xE3A05001; call a32_emit32  # mov r5, #1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0xE3A0200A, 0xE3A03000  # mov r2, #10 ; mov r3, #0
    mov edi, 0xE3A0C001; call a32_emit32  # mov r12, #1 (unsigned quot, rem in r3:r2)
    mov edi, A32_HELPER_DIVMOD64; call a32_emit_bl_helper
    WORD_PAIR 0xE2822030, 0xE5642001  # add r2, r2, #48 ; strb r2, [r4, #-1]!
    mov edi, 0xE190C001; call a32_word_b_ne  # orrs r12, r0, r1
    call a32_patch_b_r13
    WORDS
    .long 0xE3550000         # cmp r5, #0
    .long 0x13A0102D         # movne r1, #45
    .long 0x15641001         # strbne r1, [r4, #-1]!
    .long 0xE28D2020         # add r2, sp, #32
    .long 0xE0422004         # sub r2, r2, r4
    WORDS_END
    bt rbx, HELPER_SB_APPEND_INT; jnc .La32h_decimal_str
    bt rbx, HELPER_I64_TO_STR; jnc 1f
    mov edi, 0xE3560000; call a32_word_b_eq            # cmp r6, #0
    push rax
1:
    WORD_PAIR 0xE1A00006, 0xE1A01004  # mov r0, r6 ; mov r1, r4
    mov edi, HELPER_VEC_PUSH; call a32_emit_bl_helper
    bt rbx, HELPER_I64_TO_STR; jnc .La32h_decimal_done
    call a32_b_al; mov r14, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
.La32h_decimal_str:
    mov edi, 0xE1A00002; call a32_emit32            # mov r0, r2
    mov edi, HELPER_STR_ALLOC; call a32_emit_bl_helper
    WORD_PAIR 0xE1A01000, 0xE28D2020  # mov r1, r0 ; add r2, sp, #32
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0xE4D43001, 0xE4C13001  # ldrb r3, [r4], #1 ; strb r3, [r1], #1
    mov edi, 0xE1540002; call a32_word_b_ne  # cmp r4, r2
    call a32_patch_b_r13
    bt rbx, HELPER_SB_APPEND_INT; jnc .La32h_decimal_done
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
.La32h_decimal_done:
    WORD_PAIR 0xE28DD020, 0xE8BD8070  # add sp, sp, #32 ; pop {r4, r5, r6, pc}

    # VEC_PUSH appends r2 bytes from r1 to the builder in r0. Capacity
    # doubles until that would exceed INT_MAX, then grows by the exact need.
.La32h_sb_write:
    bt qword ptr [rip + g_used_helpers], HELPER_VEC_PUSH; jnc .La32h_alloc
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_VEC_PUSH * 8], rax
    WORDS
    .long 0xE3520000         # cmp r2, #0
    .long 0x012FFF1E         # bxeq lr
    .long 0xE92D47F0         # push {r4, r5, r6, r7, r8, r9, r10, lr}
    .long 0xE1A08000         # mov r8, r0
    .long 0xE1A09001         # mov r9, r1
    .long 0xE1A0A002         # mov r10, r2
    .long 0xE5986008         # ldr r6, [r8, #8]
    .long 0xE096C00A         # adds r12, r6, r10
    WORDS_END
    call a32_b_hs
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, CC_MI; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    WORD_PAIR 0xE5980000, 0xE5981010  # ldr r0, [r8] ; ldr r1, [r8, #16]
    mov edi, 0xE151000C; call a32_word_b_hs  # cmp r1, r12
    push rax
    WORDS
    .long 0xE1A02081         # mov r2, r1, lsl #1
    .long 0xE3520A01         # cmp r2, #4096
    .long 0x33A02A01         # movlo r2, #4096
    .long 0xE152000C         # cmp r2, r12
    .long 0x31A0200C         # movlo r2, r12
    .long 0xE3520000         # cmp r2, #0
    .long 0x41A0200C         # movmi r2, r12
    .long 0xE1A06002         # mov r6, r2
    .long 0xE3500000         # cmp r0, #0
    WORDS_END
    call a32_b_ne; push rax
    WORDS
    .long 0xE1A01006         # mov r1, r6
    .long 0xE3A02003         # mov r2, #3
    .long 0xE3A03022         # mov r3, #34
    .long 0xE3E04000         # mvn r4, #0
    .long 0xE3A05000         # mov r5, #0
    .long 0xE3A070C0         # mov r7, #192
    WORDS_END
    call a32_b_al; push rax
    pop r14
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORD_PAIR 0xE3A03001, 0xE3A070A3  # MREMAP_MAYMOVE ; SYS_mremap = 163
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORD_PAIR 0xEF000000, 0xE3700A01  # svc #0 ; cmn r0, #4096
    call a32_b_hs
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE3500000; call a32_word_b_eq            # cmp r0, #0
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    WORD_PAIR 0xE5880000, 0xE5886010  # str r0, [r8] ; str r6, [r8, #16]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORD_PAIR 0xE5981008, 0xE0800001  # ldr r1, [r8, #8] ; add r0, r0, r1
    WORD_PAIR 0xE081100A, 0xE5881008  # add r1, r1, r10 ; str r1, [r8, #8]
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0xE4D92001, 0xE4C02001  # ldrb r2, [r9], #1 ; strb r2, [r0], #1
    mov edi, 0xE25AA001; call a32_word_b_ne  # subs r10, r10, #1
    call a32_patch_b_r13
    mov edi, 0xE8BD87F0; call a32_emit32            # pop {r4, r5, r6, r7, r8, r9, r10, pc}

    # Allocate a NUL-terminated string of r0 bytes. The first 64 KiB are in
    # BSS, preceded by {head, cursor, available, reserved}. Additional slabs
    # form a linked list with {previous, mapped bytes} before each payload.
    # Keep escaping strings valid for the process lifetime.
.La32h_alloc:
    bt rbx, HELPER_STR_ALLOC; jnc .La32h_os_ac
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_ALLOC * 8], rax
    WORD_PAIR 0xE92D41F0, 0xE3500000  # push {r4, r5, r6, r7, r8, lr} ; cmp r0, #0
    mov edi, CC_MI; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE2908009; call a32_word_b_mi            # adds r8, r0, #9
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE2488008; call a32_emit32            # sub r8, r8, #8
    mov edi, 6; mov esi, PATCH_BSS; xor edx, edx; call a32_mov_abs
    WORDS
    .long 0xE5962004         # ldr r2, [r6, #4]
    .long 0xE5963008         # ldr r3, [r6, #8]
    .long 0xE3520000         # cmp r2, #0
    .long 0x02862010         # addeq r2, r6, #16
    .long 0x03A03801         # moveq r3, #65536
    .long 0xE1530008         # cmp r3, r8
    WORDS_END
    call a32_b_hs; push rax
    # mmap2(NULL, max(65536, bytes + 8), PROT_READ|PROT_WRITE, MAP_PRIVATE|MAP_ANONYMOUS, -1, 0)
    WORDS
    .long 0xE3A00000         # mov r0, #0
    .long 0xE2881008         # add r1, r8, #8
    .long 0xE3510801         # cmp r1, #65536
    .long 0x33A01801         # movlo r1, #65536
    .long 0xE3A02003         # mov r2, #3
    .long 0xE3A03022         # mov r3, #34
    .long 0xE3E04000         # mvn r4, #0
    .long 0xE3A05000         # mov r5, #0
    .long 0xE3A070C0         # mov r7, #192
    .long 0xEF000000         # svc #0
    .long 0xE3700A01         # cmn r0, #4096
    WORDS_END
    call a32_b_hs
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE3500000; call a32_word_b_eq            # cmp r0, #0
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    WORDS
    .long 0xE5962000         # ldr r2, [r6]
    .long 0xE5802000         # str r2, [r0]
    .long 0xE5801004         # str r1, [r0, #4]
    .long 0xE5860000         # str r0, [r6]
    .long 0xE2802008         # add r2, r0, #8
    .long 0xE2413008         # sub r3, r1, #8
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORDS
    .long 0xE1A00002         # mov r0, r2
    .long 0xE0822008         # add r2, r2, r8
    .long 0xE0433008         # sub r3, r3, r8
    .long 0xE5862004         # str r2, [r6, #4]
    .long 0xE5863008         # str r3, [r6, #8]
    .long 0xE3A01000         # mov r1, #0
    .long 0xE5421001         # strb r1, [r2, #-1]
    .long 0xE8BD81F0         # pop {r4, r5, r6, r7, r8, pc}
    WORDS_END

    # Rewind to the mark at sp. Unmap only slabs created after that mark.
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz .La32h_concat
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_SCOPE * 8], rax
    WORD_PAIR 0xE92D4083, 0xE59D301C  # push {r0, r1, r7, lr} ; ldr r3, [sp, #28]
    mov edi, 0xE5930000; call a32_emit32  # ldr r0, [r3]
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0xE59D1010, 0xE1500001  # ldr r1, [sp, #16] ; cmp r0, r1
    call a32_b_eq; push rax
    WORDS
    .long 0xE5902000         # ldr r2, [r0]
    .long 0xE5901004         # ldr r1, [r0, #4]
    .long 0xE3A0705B         # mov r7, #91
    .long 0xEF000000         # svc #0
    .long 0xE3500000         # cmp r0, #0
    WORDS_END
    call a32_b_ne
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, 0xE1A00002; call a32_word_b_al            # mov r0, r2
    call a32_patch_b_r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORD_PAIR 0xE28DC010, 0xE89C0007  # add r12, sp, #16 ; ldm r12, {r0, r1, r2}
    WORD_PAIR 0xE8830007, 0xE8BD8083  # stm r3, {r0, r1, r2} ; pop {r0, r1, r7, pc}

.La32h_concat:
    bt rbx, HELPER_STR_CONCAT; jnc .La32h_slice
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_CONCAT * 8], rax
    WORD_PAIR 0xE92D4070, 0xE1A04000  # push {r4, r5, r6, lr} ; mov r4, r0
    mov edi, 0xE1A05001; call a32_emit32  # mov r5, r1
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper
    WORD_PAIR 0xE1A06000, 0xE1A00005  # mov r6, r0 ; mov r0, r5
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper
    mov edi, 0xE0900006; call a32_word_b_hs            # adds r0, r0, r6
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    mov edi, HELPER_STR_ALLOC; call a32_emit_bl_helper
    mov edi, 0xE1A01000; call a32_emit32            # mov r1, r0
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0xE4D42001, 0xE3520000  # ldrb r2, [r4], #1 ; cmp r2, #0
    mov edi, 0x14C12001; call a32_word_b_ne  # strbne r2, [r1], #1
    call a32_patch_b_r13
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0xE4D52001, 0xE3520000  # ldrb r2, [r5], #1 ; cmp r2, #0
    mov edi, 0x14C12001; call a32_word_b_ne  # strbne r2, [r1], #1
    call a32_patch_b_r13
    mov edi, 0xE8BD8070; call a32_emit32            # pop {r4, r5, r6, pc}

    # slice(s, start, end) checks unsigned start <= end <= s.len().
.La32h_slice:
    bt rbx, HELPER_STR_SLICE; jnc .La32h_trim
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_SLICE * 8], rax
    WORD_PAIR 0xE92D4070, 0xE1510002  # push {r4, r5, r6, lr} ; cmp r1, r2
    mov edi, CC_HI; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    WORD_PAIR 0xE0804001, 0xE0425001  # add r4, r0, r1 ; sub r5, r2, r1
    mov edi, 0xE1A06002; call a32_emit32  # mov r6, r2
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper
    mov edi, 0xE1560000; call a32_emit32            # cmp r6, r0
    mov edi, CC_HI; call a32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [r12 + HELPER_TRAP * 8]; call a32_patch_b
    call a32_b_al; mov r14, rax
.La32h_trim:
    bt rbx, HELPER_STR_TRIM; jnc .La32h_copy_str
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_TRIM * 8], rax
    WORD_PAIR 0xE92D4070, 0xE1A04000  # push {r4, r5, r6, lr} ; mov r4, r0
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper
    mov edi, 0xE1A05000; call a32_emit32            # mov r5, r0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE3550000; call a32_word_b_eq            # cmp r5, #0
    push rax
    WORDS
    .long 0xE5D41000         # ldrb r1, [r4]
    .long 0xE3510020         # cmp r1, #32
    .long 0x13510009         # cmpne r1, #9
    .long 0x1351000A         # cmpne r1, #10
    .long 0x1351000D         # cmpne r1, #13
    .long 0x02844001         # addeq r4, r4, #1
    .long 0x02455001         # subeq r5, r5, #1
    WORDS_END
    call a32_b_eq
    call a32_patch_b_r13
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    .long 0xE2451001         # sub r1, r5, #1
    .long 0xE7D41001         # ldrb r1, [r4, r1]
    .long 0xE3510020         # cmp r1, #32
    .long 0x13510009         # cmpne r1, #9
    .long 0x1351000A         # cmpne r1, #10
    .long 0x1351000D         # cmpne r1, #13
    .long 0x02455001         # subeq r5, r5, #1
    WORDS_END
    call a32_b_eq
    call a32_patch_b_r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b

    # Slice, trim and builder snapshots copy r5 bytes from r4.
.La32h_copy_str:
    bt rbx, HELPER_STR_SLICE; jc 1f
    bt rbx, HELPER_STR_TRIM; jc 1f
    bt rbx, HELPER_SB_TO_STR; jnc .La32h_os_ac
1:  bt rbx, HELPER_SB_TO_STR; jnc 3f
    call a32_b_al; push rax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_TO_STR * 8], rax
    WORD_PAIR 0xE92D4070, 0xE5904000  # push {r4, r5, r6, lr} ; ldr r4, [r0]
    mov edi, 0xE5905008; call a32_emit32  # ldr r5, [r0, #8]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
3:  bt rbx, HELPER_STR_SLICE; jnc 2f
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
2:
    mov edi, 0xE1A00005; call a32_emit32            # mov r0, r5
    mov edi, HELPER_STR_ALLOC; call a32_emit_bl_helper
    WORD_PAIR 0xE1A01000, 0xE3550000  # mov r1, r0 ; cmp r5, #0
    mov edi, 0x8BD8070; call a32_emit32  # popeq {r4, r5, r6, pc}
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0xE4D42001, 0xE4C12001  # ldrb r2, [r4], #1 ; strb r2, [r1], #1
    mov edi, 0xE2555001; call a32_word_b_ne  # subs r5, r5, #1
    call a32_patch_b_r13
    mov edi, 0xE8BD8070; call a32_emit32            # pop {r4, r5, r6, pc}

    # --- HELPER_OS_ARGC() -> r1:r0 ---
.La32h_os_ac:
    bt rbx, HELPER_OS_ARGC; jnc .La32h_os_arg
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    xor edi, edi; mov esi, PATCH_BSS; mov edx, 0x60000; call a32_mov_abs
    WORD_PAIR 0xE5900000, 0xE3A01000  # mov r1, #0
    mov edi, 0xE12FFF1E; call a32_emit32

    # --- HELPER_OS_ARG(r1:r0 = idx) -> r0 (cstr or "") ---
.La32h_os_arg:
    bt rbx, HELPER_OS_ARG; jnc .La32h_os_now_ms
    lea rdi, [rip + .La32_s_empty]; xor esi, esi; call a32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    mov edi, 0xE3510000; call a32_word_b_ne            # cmp r1, #0
    push rax
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_LT; call a32_emit_b_ph; push rax
    mov edi, 1; mov esi, PATCH_BSS; mov edx, 0x60000; call a32_mov_abs
    WORD_PAIR 0xE5912000, 0xE1500002  # r2 = argc
    mov edi, CC_GE; call a32_emit_b_ph; push rax
    WORD_PAIR 0xE5912004, 0xE7920100  # r2 = argv ; ldr r0, [r2, r0, lsl #2]
    mov edi, 0xE12FFF1E; call a32_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r14d; call a32_mov_abs
    mov edi, 0xE12FFF1E; call a32_emit32

    # --- HELPER_OS_NOW_MS() -> r1:r0 (64-bit Unix ms, Y2038-safe) ---
.La32h_os_now_ms:
    bt rbx, HELPER_OS_NOW_MS; jnc .La32h_fs_write
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_NOW_MS * 8], rax
    WORD_PAIR 0xE92D40F0, 0xE24DD010  # push {r4, r5, r6, r7, lr} ; sub sp, sp, #16
    WORD_PAIR 0xE3A00000, 0xE1A0100D  # CLOCK_REALTIME = 0 ; r1 = sp (&timespec64)
    mov edi, 7; mov esi, 403; call a32_mov_imm32    # SYS_clock_gettime64 = 403
    WORD_PAIR 0xEF000000, 0xE3500000  # svc #0 ; cmp r0, #0
    call a32_b_ne; push rax    # [1] fallback to 32-bit clock_gettime
    WORD_PAIR 0xE59D4000, 0xE59D5004  # ldr r4, [sp, #0] (sec_lo) ; ldr r5, [sp, #4] (sec_hi)
    mov edi, 0xE59D0008; call a32_word_b_al  # ldr r0, [sp, #8] (nsec)
    mov r14, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1]
    WORD_PAIR 0xE3A00000, 0xE1A0100D  # CLOCK_REALTIME = 0 ; r1 = sp (&timespec32)
    mov edi, 7; mov esi, 263; call a32_mov_imm32    # SYS_clock_gettime = 263
    WORD_PAIR 0xEF000000, 0xE59D4000  # svc #0 ; ldr r4, [sp, #0] (sec32)
    WORD_PAIR 0xE1A05FC4, 0xE59D0004  # asr r5, r4, #31 (sec_hi) ; ldr r0, [sp, #4] (nsec)
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    # r2 = nsec / 1_000_000 via umull with ceil(2^50 / 1_000_000) = 0x431BDE83
    mov edi, 1; mov esi, 0x431BDE83; call a32_mov_imm32
    WORDS
    .long 0xE0832190         # umull r2, r3, r0, r1
    .long 0xE1A02923         # lsr r2, r3, #18
    # r1:r0 = (r5:r4) * 1000 + r2
    .long 0xE3A06FFA         # mov r6, #1000
    .long 0xE0830694         # umull r0, r3, r4, r6
    .long 0xE0213695         # mla r1, r5, r6, r3
    .long 0xE0900002         # adds r0, r0, r2
    .long 0xE2A11000         # adc r1, r1, #0
    .long 0xE28DD010         # add sp, sp, #16
    .long 0xE8BD80F0         # pop {r4, r5, r6, r7, pc}
    WORDS_END

    # writeFile(r0=path, r1=data, r2=Result*) uses the same write loop as
    # writeBytes. Keep the output pointer across strlen and the file I/O.
.La32h_fs_write:
    bt rbx, HELPER_FS_WRITE_FILE; jnc .La32h_fs_raw
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_WRITE_FILE * 8], rax
    WORD_PAIR 0xE92D4080, 0xE92D000F  # push {r7, lr} ; push {r0, r1, r2, r3}
    mov edi, 0xE1A00001; call a32_emit32  # mov r0, r1
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper
    WORD_PAIR 0xE1A02000, 0xE8BD0003  # mov r2, r0 ; pop {r0, r1}
    mov edi, 3; mov esi, 0644; call a32_mov_imm32
    mov edi, HELPER_FS_RAW_IO; call a32_emit_bl_helper
    WORDS
    .long 0xE8BD1008         # pop {r3, r12}
    .long 0xE3500000         # cmp r0, #0
    .long 0xA1A01000         # movge r1, r0
    .long 0xA3A00000         # movge r0, #0
    .long 0xE3500000         # cmp r0, #0
    WORDS_END
    call a32_emit_fs_result

    # rawIO(r0=path, r1=ptr, r2=len, r3=0 for read or file mode for write)
    # returns bytes transferred or -1 with positive errno in r1.
.La32h_fs_raw:
    bt rbx, HELPER_FS_RAW_IO; jnc .La32h_fsex
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_RAW_IO * 8], rax
    WORDS
    .long 0xE92D47F0         # push {r4, r5, r6, r7, r8, r9, r10, lr}
    .long 0xE1A04000         # mov r4, r0
    .long 0xE1A05001         # mov r5, r1
    .long 0xE1A06002         # mov r6, r2
    .long 0xE1A08003         # mov r8, r3
    .long 0xE3580000         # cmp r8, #0
    .long 0x03A09003         # moveq r9, #3
    .long 0x13A09004         # movne r9, #4
    .long 0x03A0A000         # moveq r10, #0
    .long 0x1300A241         # movwne r10, #0x241
    WORDS_END
    # Retry open and read/write on EINTR.
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    .long 0xE1A00004         # mov r0, r4
    .long 0xE1A0100A         # mov r1, r10
    .long 0xE1A02008         # mov r2, r8
    .long 0xE3A07005         # mov r7, #5
    .long 0xEF000000         # svc #0
    .long 0xE3700004         # cmn r0, #4
    WORDS_END
    call a32_b_eq; call a32_patch_b_r13
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, CC_LT; call a32_emit_b_ph; mov r14, rax    # open failed
    WORD_PAIR 0xE1A04000, 0xE3A08000  # r4 = fd ; r8 = total
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE1580006; call a32_word_b_hs            # cmp r8, r6
    mov r15, rax    # done
    WORDS
    .long 0xE1A00004         # mov r0, r4
    .long 0xE0851008         # add r1, r5, r8
    .long 0xE0462008         # sub r2, r6, r8
    .long 0xE1A07009         # mov r7, r9
    .long 0xEF000000         # svc #0
    .long 0xE3700004         # cmn r0, #4
    WORDS_END
    call a32_b_eq; call a32_patch_b_r13
    WORD_PAIR 0xE3500000, 0xC0888000  # cmp r0, #0 ; addgt r8, r8, r0
    mov edi, CC_GT; call a32_emit_b_ph; call a32_patch_b_r13
    # A zero-byte read signals EOF. A zero-byte write with data left is EIO.
    WORD_PAIR 0xB1A08000, 0x03590004  # movlt r8, r0 ; cmpeq r9, #4
    mov edi, 0x3E08004; call a32_emit32  # mvneq r8, #4
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    # Always close an opened fd once and retain the first error.
    WORDS
    .long 0xE1A00004         # mov r0, r4
    .long 0xE3A07006         # mov r7, #6
    .long 0xEF000000         # svc #0
    .long 0xE3580000         # cmp r8, #0
    .long 0xB1A00008         # movlt r0, r8
    .long 0xE3500000         # cmp r0, #0
    .long 0xA1A00008         # movge r0, r8
    .long 0xA8BD87F0         # popge {r4, r5, r6, r7, r8, r9, r10, pc}
    WORDS_END
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORD_PAIR 0xE2601000, 0xE3E00000  # rsb r1, r0, #0 ; mvn r0, #0
    mov edi, 0xE8BD87F0; call a32_emit32  # pop {r4, r5, r6, r7, r8, r9, r10, pc}

    # --- HELPER_FS_EXISTS(r0=path) -> r0=0/1 ---
.La32h_fsex:
    bt rbx, HELPER_FS_EXISTS; jnc .La32h_fsstat
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_EXISTS * 8], rax
    WORDS
    .long 0xE92D4080         # push {r7, lr}
    .long 0xE3A01000         # r1 = 0 (F_OK)
    .long 0xE3A07021         # SYS_access = 33
    .long 0xEF000000
    .long 0xE3500000
    .long 0xE3A00000
    .long 0x03A00001         # moveq r0, #1
    .long 0xE8BD8080         # pop {r7, pc}
    WORDS_END

    # stat64 follows symlinks. ARM EABI st_mode is at 16, st_size at 48.
    # r0 = path, r2 = S_IFREG/S_IFDIR or zero for fileSize, r3 = Result*
.La32h_fsstat:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_STAT_OP; jz .La32h_fspath
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_STAT_OP * 8], rax
    WORDS
    .long 0xE92D4080         # push {r7, lr}
    .long 0xE24DD068         # sub sp, sp, #104
    .long 0xE1A0100D         # mov r1, sp
    .long 0xE3A070C3         # mov r7, #195
    .long 0xEF000000         # svc #0
    .long 0xE3520000         # cmp r2, #0
    WORDS_END
    call a32_b_eq; push rax    # fileSize
    WORDS
    .long 0xE3500000         # cmp r0, #0
    .long 0x059D1010         # ldreq r1, [sp, #16]
    .long 0x02011A0F         # andeq r1, r1, #0xf000
    .long 0x01510002         # cmpeq r1, r2
    .long 0x03A00001         # moveq r0, #1
    .long 0x13A00000         # movne r0, #0
    .long 0xE28DD068         # add sp, sp, #104
    .long 0xE8BD8080         # pop {r7, pc}
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    # Full 64-bit st_size on success, or positive errno on failure.
    mov edi, 0xE3500000; call a32_word_b_ne            # cmp r0, #0
    push rax    # error
    WORD_PAIR 0xE59D1030, 0xE59D2034  # ldr r1, [sp, #48] (st_size lo) ; ldr r2, [sp, #52] (st_size hi)
    mov edi, 0xE3A00000; call a32_word_b_al  # mov r0, #0 (Ok tag)
    mov r14, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORD_PAIR 0xE2601000, 0xE3A02000  # rsb r1, r0, #0 (errno) ; mov r2, #0
    mov edi, 0xE3A00001; call a32_emit32  # mov r0, #1 (Err tag)
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORDS
    .long 0xE28DD068         # add sp, sp, #104
    .long 0xE3A0C000         # mov r12, #0
    .long 0xE5830000         # str r0, [r3]
    .long 0xE583C004         # str r12, [r3, #4]
    .long 0xE5831008         # str r1, [r3, #8]
    .long 0xE583200C         # str r2, [r3, #12]
    .long 0xE1A00003         # mov r0, r3
    .long 0xE8BD8080         # pop {r7, pc}
    WORDS_END

    # r0 = path, r1 = mode or new path, r2 = syscall number, r3 = Result*
.La32h_fspath:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_PATH_OP; jz .La32h_sleep
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_PATH_OP * 8], rax
    WORDS
    .long 0xE92D4080         # push {r7, lr}
    .long 0xE1A07002         # mov r7, r2
    .long 0xEF000000         # svc #0
    .long 0xE3500000         # cmp r0, #0
    .long 0xE2601000         # rsb r1, r0, #0
    WORDS_END
    call a32_emit_fs_result

    # 64-bit sleepMs(r1:r0 = ms) using clock_nanosleep_time64 with nanosleep fallback.
.La32h_sleep:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC; jz .La32h_osexec
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_MISC * 8], rax
    WORDS
    .long 0xE3510000         # cmp r1, #0
    .long 0xB12FFF1E         # bxlt lr
    .long 0x03500000         # cmpeq r0, #0
    .long 0x012FFF1E         # bxeq lr
    .long 0xE92D4090         # push {r4, r7, lr}
    .long 0xE3A02FFA         # mov r2, #1000
    .long 0xE3A03000         # mov r3, #0
    .long 0xE3A0C001         # mov r12, #1 (unsigned quot, rem in r3:r2)
    WORDS_END
    mov edi, A32_HELPER_DIVMOD64; call a32_emit_bl_helper
    mov edi, 4; mov esi, 1000000; call a32_mov_imm32
    WORD_PAIR 0xE0020294, 0xE3A03000  # mul r2, r4, r2 (nsec = rem_ms * 1e6) ; mov r3, #0 (nsec hi)
    mov edi, 0xE92D000F; call a32_emit32  # push {r0, r1, r2, r3} (timespec64)
    mov edi, 7; mov esi, 407; call a32_mov_imm32    # SYS_clock_nanosleep_time64 = 407
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    .long 0xE3A00000         # CLOCK_REALTIME = 0
    .long 0xE3A01000         # flags = 0
    .long 0xE1A0200D         # req = sp
    .long 0xE1A0300D         # rem = sp
    .long 0xEF000000         # svc #0
    .long 0xE3700004         # cmn r0, #4 (-EINTR)
    WORDS_END
    call a32_b_eq; call a32_patch_b_r13
    mov edi, 0xE3700026; call a32_word_b_ne            # cmn r0, #38 (-ENOSYS)
    push rax    # done
    # Fallback to 32-bit SYS_nanosleep (162): pack {sec_lo, nsec_lo} at [sp, sp+4]
    WORD_PAIR 0xE59D2008, 0xE58D2004  # ldr r2, [sp, #8] (nsec) ; str r2, [sp, #4]
    mov edi, 0xE3A070A2; call a32_emit32  # SYS_nanosleep = 162
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0xE1A0000D, 0xE1A0100D  # req = sp ; rem = sp
    WORD_PAIR 0xEF000000, 0xE3700004  # svc #0 ; cmn r0, #4 (-EINTR)
    call a32_b_eq; call a32_patch_b_r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    WORD_PAIR 0xE28DD010, 0xE8BD8090  # add sp, sp, #16 ; pop {r4, r7, pc}

    # --- HELPER_OS_EXEC(r0=cmd) -> r0=exit_code ---
.La32h_osexec:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC; jz .La32h_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_EXEC * 8], rax
    WORDS
    .long 0xE92D4090         # push {r4, r7, lr}
    .long 0xE1A04000         # r4 = cmd
    .long 0xE3A07002         # SYS_fork = 2
    .long 0xEF000000
    .long 0xE3500000
    WORDS_END
    mov edi, CC_LT; call a32_emit_b_ph; push rax    # [1] err
    call a32_b_ne; push rax    # [2] parent
    # child: argv on stack = {"/bin/sh", "-c", cmd, NULL}
    mov edi, 0xE24DD010; call a32_emit32            # sub sp, sp, #16
    lea rdi, [rip + .La32_s_sh]; mov esi, 7; call a32_add_rodata
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, eax; call a32_mov_abs
    mov edi, 0xE58D0000; call a32_emit32            # [sp+0] = "/bin/sh"
    lea rdi, [rip + .La32_s_dashc]; mov esi, 2; call a32_add_rodata
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, eax; call a32_mov_abs
    mov edi, 0xE58D1004; call a32_emit32            # [sp+4] = "-c"
    WORDS
    .long 0xE58D4008         # [sp+8] = cmd
    .long 0xE3A02000         # r2 = 0
    .long 0xE58D200C         # [sp+12] = NULL
    .long 0xE1A0100D         # r1 = sp (argv)
    .long 0xE3A0700B         # SYS_execve = 11
    .long 0xEF000000
    .long 0xE3A0007F         # exit(127)
    .long 0xE3A070F8
    .long 0xEF000000
    WORDS_END
    # parent:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [2]
    WORDS
    .long 0xE24DD008         # sub sp, sp, #8
    .long 0xE1A0100D         # r1 = sp (&status)
    .long 0xE3A02000
    .long 0xE3A03000
    .long 0xE3A07072         # SYS_wait4 = 114
    .long 0xEF000000
    .long 0xE59D0000         # r0 = status
    .long 0xE28DD008
    .long 0xE1A00420         # lsr r0, r0, #8
    .long 0xE20000FF         # and r0, r0, #0xFF
    WORDS_END
    call a32_b_al; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1]
    mov edi, 0xE3E00000; call a32_emit32            # mov r0, #-1
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE8BD8090; call a32_emit32

.La32h_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

SEC_RODATA
.La32_s_main:   .asciz "main"
.La32_bools:
.La32_s_true:   .asciz "true"
.La32_s_false:  .asciz "false"
.La32_s_empty:  .asciz ""
.La32_s_sh:     .asciz "/bin/sh"
.La32_s_dashc:  .asciz "-c"
.La32_s_trap:   .asciz "runtime error\n"
.La32_s_nop:    .asciz "nop"
.La32_s_wfi:    .asciz "wfi"
.La32_s_dmb:    .asciz "dmb"
.La32_e_nomain: .asciz "error[E0302]: missing entry point function 'main'\n  caused by: executable targets require either 'function main()' or top-level statements\n  help / what you can do: add 'function main() { ... }' to your source file\n"
.La32_ty_size:
    .byte 0, 8, 1, 4, 4, 1, 2, 4, 1, 2, 4, 8, 4, 4, 0, 0
