# compiler/backend/arm64/modules/rt_str_arena.inc — Runtime: str arena/scope/len/concat/parse
.Lash_alloc:
    # HELPER_STR_ALLOC(x0=size). The first slab is the existing BSS
    # reservation. Extend with fresh slabs so escaping strings stay valid.
    bt rbx, HELPER_STR_ALLOC
    jnc .Lash_len
    bts rbx, HELPER_VEC_GROW
    bts qword ptr [rip + g_used_helpers], HELPER_VEC_GROW
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    jne 2f
    cmp qword ptr [rip + g_bss_size], 0x60000
    jae 1f
    mov qword ptr [rip + g_bss_size], 0x60000
    jmp 1f
2:  cmp qword ptr [rip + g_bss_size], 0x170000
    jae 1f
    mov qword ptr [rip + g_bss_size], 0x170000
1:  mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_ALLOC * 8], rax
    WORDS
    .long 0x91001C00         # add x0, x0, #7
    .long 0x927DF000         # and x0, x0, #-8
    .long 0xF100001F         # cmp x0, #0
    .long 0x5400004C         # b.gt valid
    .long 0xD4200000         # brk #0
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    mov edi, 0x91404108; call a64_emit32    # add x8, x8, #0x10000
    # Programs with sync.spawn share this arena. cg_check_str_loop already
    # excludes them from rewinds. Hold the lock at +24 through both claim
    # and refill so no two workers receive the same bytes. Only x8..x10
    # are scratch registers in HELPER_STR_ALLOC.
    test qword ptr [rip + g_used_helpers2], HBIT2_SYNC_OP
    jz .Lash_claim
    mov edi, 0x91006108; call a64_emit32    # add x8, x8, #24
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x885FFD09; call a64_word_cbnz_x9    # ldaxr w9, [x8]
    mov r14, rax
    WORD_PAIR 0x52800029, 0x880A7D09  # mov w9, #1 ; stxr w10, w9, [x8]
    mov edi, 10; call a64_emit_cbz_ph; mov r15, rax
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xD503203F; call a64_word_b_to_r13    # yield
    mov edi, r15d; call a64_patch_b19_here
    mov edi, 0xD1006108; call a64_emit32    # sub x8, x8, #24
.Lash_claim:
    mov edi, 0xA9402909; call a64_word_cbnz_x9    # ldp x9, x10, [x8] (cursor, remaining)
    mov r14, rax
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    jne 2f
    mov edi, 0x91010109; call a64_emit32    # add x9, x8, #64 (UEFI compact 320KB slab)
    mov edi, 10; mov esi, 0x50000 - 64; call a64_mov_imm64
    jmp 3f
2:  mov edi, 0x91418109; call a64_emit32    # add x9, x8, #0x60, lsl #12 (bss+0x70000, 1MB lazy BSS slab!)
    mov edi, 10; mov esi, 0x100000; call a64_mov_imm64
3:  mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xEB00015F; call a64_word_b_lo    # cmp x10, x0
    mov r14, rax # b.lo extend
    mov r15, qword ptr [rip + g_code_len]
    WORD_PAIR 0xCB00014A, 0x8B000120  # sub x10, x10, x0 ; add x0, x9, x0
    mov edi, 0xA9002900; call a64_emit32  # stp x0, x10, [x8]
    test qword ptr [rip + g_used_helpers2], HBIT2_SYNC_OP
    jz .Lash_claimed
    WORD_PAIR 0x91006108, 0x889FFD1F  # add x8, x8, #24 ; stlr wzr, [x8]
.Lash_claimed:
    WORD_PAIR 0xAA0903E0, 0xD65F03C0  # mov x0, x9
    mov edi, r14d; call a64_patch_b19_here
    # Take a block that an earlier loop round has finished with.
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE
    jz 1f
    .irp word, 0xF9401509, 0xB4000209, 0x529FFE0A, 0x72A001EA, 0xEB0A001F, 0x54000188, 0xF85F812A, 0xF900150A, 0xF940190A, 0xD100054A, 0xF900190A, 0xF940090A, 0xF81F812A, 0xF9000909, 0x529FFE0A, 0x72A001EA
    mov edi, \word; call a64_emit32
    .endr
    # ldr x9, [x8, #40]; cbz x9, 1f; mov w10, #0xfff0; movk w10, #0xf, lsl #16
    # cmp x0, x10; b.hi 1f; ldur x10, [x9, #-8]; str x10, [x8, #40]
    # ldr x10, [x8, #48]; sub x10, x10, #1; str x10, [x8, #48]
    # ldr x10, [x8, #16]; stur x10, [x9, #-8]; str x9, [x8, #16]; mov x10, #0xffff0
    call a64_emit_b_ph; mov edi, eax; mov esi, r15d; call a64_patch_b26
1:
    # The fast path clobbers x8..x10. Keep the same contract on refill.
    WORDS
    .long 0xA9BF7BE0         # stp x0, x30, [sp, #-16]!
    .long 0xA9BF0BE1         # stp x1, x2, [sp, #-16]!
    .long 0xA9BF13E3         # stp x3, x4, [sp, #-16]!
    .long 0xA9BF1BE5         # stp x5, x6, [sp, #-16]!
    .long 0xA9BF23E7         # stp x7, x8, [sp, #-16]!
    .long 0xA9BF33EB         # stp x11, x12, [sp, #-16]!
    .long 0xA9BF3BED         # stp x13, x14, [sp, #-16]!
    .long 0xA9BF43EF         # stp x15, x16, [sp, #-16]!
    .long 0xA9BF7FF1         # stp x17, xzr, [sp, #-16]!
    .long 0xA9BE7FFF         # stp xzr, xzr, [sp, #-32]!
    .long 0xF9000BFF         # str xzr, [sp, #16]
    WORDS_END
    mov esi, 0x100000 - 16                  # untouched pages of a block cost nothing
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    jne 1f
    mov esi, 65536 - 16
1:  mov edi, 1; call a64_mov_imm64
    WORD_PAIR 0xEB01001F, 0x9A812001  # cmp x0, x1 ; csel x1, x0, x1, hs
    WORD_PAIR 0x910003E0, 0xD2800022  # mov x0, sp ; mov x2, #1
    mov edi, HELPER_VEC_GROW; call a64_helper_direct
    WORDS
    .long 0xF9400BEA         # ldr x10, [sp, #16]
    .long 0xA8C27FE9         # ldp x9, xzr, [sp], #32
    .long 0xA8C17FF1         # ldp x17, xzr, [sp], #16
    .long 0xA8C143EF         # ldp x15, x16, [sp], #16
    .long 0xA8C13BED         # ldp x13, x14, [sp], #16
    .long 0xA8C133EB         # ldp x11, x12, [sp], #16
    .long 0xA8C123E7         # ldp x7, x8, [sp], #16
    WORDS_END
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je 10f
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE
    jz 1f
10: WORD_PAIR 0xF9400901, 0xF81F8121  # ldr x1, [x8, #16] ; stur x1, [x9, #-8]
    mov edi, 0xF9000909; call a64_emit32  # str x9, [x8, #16]
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    jne 1f
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000001; call a64_emit32  # adrp x1, data_page
    mov edi, r13d; mov esi, PATCH_DATA; xor edx, edx; call patch_add_plain
    mov edi, 0xF9001828; call a64_emit32  # str x8, [x1, #48] (UEFI_DATA_ARENA_HEAD)
1:
    WORD_PAIR 0xA8C11BE5, 0xA8C113E3  # ldp x5, x6, [sp], #16 ; ldp x3, x4, [sp], #16
    WORD_PAIR 0xA8C10BE1, 0xA8C17BE0  # ldp x1, x2, [sp], #16 ; ldp x0, x30, [sp], #16
    call a64_emit_b_ph; mov edi, eax; mov esi, r15d; call a64_patch_b26
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    jne .Lash_len
    test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_FS
    jnz 11f
    bt qword ptr [rip + g_used_helpers2], UEFI_VAR_BIT
    jnc .Lash_len
11: call a64_emit_uefi_try_alloc_helper

.Lash_len:
    # --- HELPER_STR_LEN(x0=s) -> x0=len (4-slot O(1) L1 cache + 64B unrolled page-safe NEON) ---
    bt rbx, HELPER_STR_LEN
    jnc .Lash_concat
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_LEN * 8], rax
    # Most strings end within 16 bytes. Look there before the saved lengths.
    WORDS
    .long 0x92402C02         # and x2, x0, #0xfff
    .long 0xF13FC05F         # cmp x2, #0xff0
    .long 0x54000148         # b.hi longer
    .long 0x3DC00000         # ldr q0, [x0]
    .long 0x4E209800         # cmeq v0.16b, v0.16b, #0
    .long 0x0F0C8400         # shrn v0.8b, v0.8h, #4
    .long 0x9E660002         # fmov x2, d0
    .long 0xB40000A2         # cbz x2, longer
    .long 0xDAC00042         # rbit x2, x2
    .long 0xDAC01042         # clz x2, x2
    .long 0xD342FC40         # lsr x0, x2, #2
    .long 0xD65F03C0         # ret
    WORDS_END
    cmp qword ptr [rip + cg_str_reset_shared], 0
    jne .Lash_len_scan
    bt qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    jnc .Lash_len_scan
    cmp qword ptr [rip + g_bss_size], 0x61000
    jae 91f
    mov qword ptr [rip + g_bss_size], 0x61000
91: mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x90000010; call a64_emit32    # adrp x16, bss_page
    mov edi, r13d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    mov edi, 0x91418210; call a64_emit32    # add x16, x16, #0x60, lsl #12
    mov edi, 0x91050210; call a64_emit32    # add x16, x16, #0x140
    # Check 4 cache slots in 1 cache line (clobbers only x1, x2, x16)
    mov edi, 0xA9400A01; call a64_emit32    # ldp x1, x2, [x16, #0]
    mov edi, 0xEB01001F; call a64_word_b_eq    # cmp x0, x1
    push rax # [c0]
    WORD_PAIR 0xA9410A01, 0xEB01001F  # ldp x1, x2, [x16, #16]
    call a64_b_eq; push rax # [c1]
    WORD_PAIR 0xA9420A01, 0xEB01001F  # ldp x1, x2, [x16, #32]
    call a64_b_eq; push rax # [c2]
    WORD_PAIR 0xA9430A01, 0xEB01001F  # ldp x1, x2, [x16, #48]
    call a64_b_eq; push rax # [c3]
    call a64_emit_b_ph; push rax            # [cmiss] b scan
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 8];  mov rsi, r13; call a64_patch_b19 # [c3]
    mov rdi, qword ptr [rsp + 16]; mov rsi, r13; call a64_patch_b19 # [c2]
    mov rdi, qword ptr [rsp + 24]; mov rsi, r13; call a64_patch_b19 # [c1]
    mov rdi, qword ptr [rsp + 32]; mov rsi, r13; call a64_patch_b19 # [c0]
    WORD_PAIR 0xAA0203E0, 0xD65F03C0  # mov x0, x2 ; ret
    pop rdi; call a64_patch_b26_here # [cmiss]
    add rsp, 32
.Lash_len_scan:
    call a64_mov_x1_x0    # mov x1, x0
    # Fast page-safe unaligned first 16B load (skips scalar prologue for 99.6% of all strings!)
    mov edi, 0x92402C22; call a64_emit32    # and x2, x1, #0xfff
    mov edi, 0xF13FC05F; call a64_word_b_hi    # cmp x2, #0xff0
    push rax # [0] b.hi align_loop
    WORD_PAIR 0x3DC00020, 0x6E31A801  # ldr q0, [x1] ; uminv b1, v0.16b
    mov edi, 0xE013C22; call a64_emit32  # umov w2, v1.b[0]
    mov edi, 2; call a64_emit_cbz_ph; push rax # [1] cbz x2, found_nul
    WORD_PAIR 0x91004021, 0x927CEC21  # add x1, x1, #16 ; and x1, x1, #-16 (now 16-byte aligned!)
    call a64_emit_b_ph; push rax            # [2] b neon64_loop
    # Rare page-edge scalar prologue until 16-byte aligned
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 16]; mov rsi, r13; call a64_patch_b19 # [0]
    mov edi, 0xF2400C3F; call a64_word_b_eq    # tst x1, #15
    push rax # [3] b.eq neon64_loop
    mov edi, 0x39400022; call a64_emit32    # ldrb w2, [x1]
    mov edi, 2; call a64_emit_cbz_ph; push rax # [4] cbz x2, done
    mov edi, 0x91000421; call a64_word_b_to_r13    # add x1, x1, #1
    # 64-byte unrolled page-safe NEON loop
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 8]; mov rsi, r13; call a64_patch_b19 # [3]
    mov rdi, qword ptr [rsp + 16]; mov rsi, r13; call a64_patch_b26 # [2]
    WORD_PAIR 0x92402C22, 0xF13F005F  # and x2, x1, #0xfff ; cmp x2, #0xfc0
    call a64_b_hi; push rax # [5] b.hi neon16_loop
    WORDS
    .long 0xAD400420         # ldp q0, q1, [x1]
    .long 0xAD410C22         # ldp q2, q3, [x1, #32]
    .long 0x6E216C04         # umin v4.16b, v0.16b, v1.16b
    .long 0x6E236C45         # umin v5.16b, v2.16b, v3.16b
    .long 0x6E256C84         # umin v4.16b, v4.16b, v5.16b
    .long 0x6E31A884         # uminv b4, v4.16b
    .long 0x0E013C82         # umov w2, v4.b[0]
    WORDS_END
    mov edi, 2; call a64_emit_cbz_ph; push rax # [6] cbz x2, neon16_loop
    mov edi, 0x91010021; call a64_word_b_to_r13    # add x1, x1, #64
    # 16-byte steps up to the zero byte, or until x1 is 64-byte aligned. An aligned
    # 64-byte read never crosses a page, so the loop above then runs to the end.
    push r13
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 8]; mov rsi, r13; call a64_patch_b19 # [6]
    mov rdi, qword ptr [rsp + 16]; mov rsi, r13; call a64_patch_b19 # [5]
    WORD_PAIR 0x3DC00020, 0x6E31A801  # ldr q0, [x1] ; uminv b1, v0.16b
    mov edi, 0xE013C22; call a64_emit32  # umov w2, v1.b[0]
    mov edi, 2; call a64_emit_cbz_ph; mov r14, rax # cbz x2, found_nul
    WORD_PAIR 0x91004021, 0xF240143F  # add x1, x1, #16 ; tst x1, #63
    call a64_b_ne
    call a64_patch_b19_r13
    call a64_emit_b_ph
    pop rsi; mov edi, eax; call a64_patch_b26
    add rsp, 16                             # discard [6], [5]
    # found_nul: branchless exact first-NUL byte offset via 4-bit nibble mask
    mov r13, qword ptr [rip + g_code_len]
    mov edi, r14d; mov rsi, r13; call a64_patch_b19
    mov rdi, qword ptr [rsp + 24]; mov rsi, r13; call a64_patch_b19 # [1]
    WORDS
    .long 0x4E209800         # cmeq v0.16b, v0.16b, #0
    .long 0x0F0C8400         # shrn v0.8b, v0.8h, #4
    .long 0x9E660002         # fmov x2, d0
    .long 0xDAC00042         # rbit x2, x2
    .long 0xDAC01042         # clz x2, x2
    .long 0x8B420821         # add x1, x1, x2, lsr #2
    WORDS_END
    # done:
    pop rdi; call a64_patch_b19_here # [4]
    add rsp, 32                             # discard [3], [2], [1], [0]
    WORD_PAIR 0xCB000020, 0xD65F03C0  # sub x0, x1, x0 ; ret

.Lash_concat:
    bt rbx, HELPER_STR_CONCAT
    jnc .Lash_slice
    call a64_emit_concat_helper

.Lash_slice:
    # --- HELPER_STR_SLICE(x0=s, x1=start, x2=end) -> x0=str (or 0 with x1=bad_idx, x2=len) ---
    bt rbx, HELPER_STR_SLICE
    jnc .Lash_starts
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_SLICE * 8], rax
    call a64_emit_net_pro
    WORD_PAIR 0xAA0003F3, 0xAA0103F4  # x19 = s ; x20 = start
    mov edi, 0xAA0203F5; call a64_emit32  # x21 = end
    mov edi, HELPER_STR_LEN; call a64_helper_direct
    WORD_PAIR 0xAA0003F6, 0xEB16029F  # x22 = len ; cmp x20, x22 (start > len?)
    call a64_b_hi; push rax # b.hi bad_start
    mov edi, 0xEB1602BF; call a64_word_b_hi    # cmp x21, x22 (end > len?)
    push rax # b.hi bad_end
    mov edi, 0xEB15029F; call a64_word_b_hi    # cmp x20, x21 (start > end?)
    push rax # b.hi bad_start
    WORD_PAIR 0xCB1402B5, 0x910006A0  # sub x21, x21, x20 (slice_len) ; add x0, x21, #1
    mov edi, HELPER_STR_ALLOC; call a64_helper_direct
    WORD_PAIR 0x8B140261, 0xAA0003E2  # add x1, x19, x20 (src) ; mov x2, x0 (dst cursor)
    call a64_cbz_x21; mov r15, rax
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0x38401429, 0x38001449  # ldrb w9, [x1], #1 ; strb w9, [x2], #1
    mov edi, 0xF10006B5; call a64_word_b_ne  # subs x21, x21, #1
    call a64_patch_b19_r13
    mov edi, r15d; call a64_patch_b19_here
    mov edi, 0x3900005F; call a64_word_b    # strb wzr, [x2]
    mov r14, rax        # b done
    # bad_start
    mov rsi, qword ptr [rip + g_code_len]
    pop rdi; call a64_patch_b19
    pop r15                                 # save bad_end
    pop rdi; call a64_patch_b19_here
    WORD_PAIR 0xAA1403E1, 0xAA1603E2  # mov x1, x20 (start) ; mov x2, x22 (len)
    call a64_zero_x0  # mov x0, #0
    call a64_emit_b_ph; push rax
    # bad_end
    mov edi, r15d; call a64_patch_b19_here
    WORD_PAIR 0xAA1503E1, 0xAA1603E2  # mov x1, x21 (end) ; mov x2, x22 (len)
    call a64_zero_x0  # mov x0, #0
    pop rdi; call a64_patch_b26_here
    mov edi, r14d; call a64_patch_b26_here
    call a64_emit_net_epi

.Lash_starts:
    # --- HELPER_STR_STARTS(x0=s, x1=pfx) -> x0=0/1 ---
    bt rbx, HELPER_STR_STARTS
    jnc .Lash_ends
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_STARTS * 8], rax
    mov r13, rax
    mov edi, 0x38401423; call a64_emit32    # ldrb w3, [x1], #1
    mov edi, 3; call a64_emit_cbz_ph; mov r14, rax
    WORD_PAIR 0x38401402, 0x6B03005F  # ldrb w2, [x0], #1 ; cmp w2, w3
    call a64_b_eq; call a64_patch_b19_r13
    WORD_PAIR 0xD2800000, 0xD65F03C0  # mov x0, #0 ; ret
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0xD2800020, 0xD65F03C0  # mov x0, #1 ; ret

.Lash_ends:
    # --- HELPER_STR_ENDS(x0=s, x1=sfx) -> x0=0/1 ---
    bt rbx, HELPER_STR_ENDS
    jnc .Lash_indexof
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_ENDS * 8], rax
    call a64_emit_net_pro
    WORD_PAIR 0xAA0003F3, 0xAA0103F4  # x19 = s ; x20 = sfx
    mov edi, HELPER_STR_LEN; call a64_helper_direct
    WORD_PAIR 0xAA0003F5, 0xAA1403E0  # x21 = len(s) ; x0 = sfx
    mov edi, HELPER_STR_LEN; call a64_helper_direct
    mov edi, 0xEB15001F; call a64_word_b_hi    # cmp x0, x21 (len(sfx) > len(s)?)
    mov r15, rax
    WORD_PAIR 0xCB0002B5, 0x8B150260  # sub x21, x21, x0 ; add x0, x19, x21
    mov edi, 0xAA1403E1; call a64_emit32  # mov x1, x20
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x38401423; call a64_emit32    # ldrb w3, [x1], #1
    mov edi, 3; call a64_emit_cbz_ph; mov r14, rax
    WORD_PAIR 0x38401402, 0x6B03005F  # ldrb w2, [x0], #1 ; cmp w2, w3
    call a64_b_eq; call a64_patch_b19_r13
    mov edi, r15d; call a64_patch_b19_here
    call a64_zero_x0    # mov x0, #0
    call a64_emit_b_ph; push rax
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    pop rdi; call a64_patch_b26_here
    call a64_emit_net_epi

.Lash_indexof:
    # Emitted via a64_emit_simd_str (16-byte NEON SIMD indexOf + str_ext + O(n) MSB Radix Sort)

.Lash_i2s:
    bt rbx, HELPER_I64_TO_STR
    jc 1f
    bt rbx, HELPER_U64_TO_STR
    jnc .Lash_f2s
1:  call a64_emit_number_helpers

.Lash_f2s:
    # --- HELPER_F64_TO_STR(x0=f64_bits) -> x0=str ---
    bt rbx, HELPER_F64_TO_STR
    jnc .Lash_parse_int
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_F64_TO_STR * 8], rax
    call a64_emit_net_pro                   # saves x19..x22 + 32B scratch; add extra 64B -> 96B
    WORD_PAIR 0xD10103FF, 0xAA0003F3  # sub sp, sp, #64 (96B total at sp) ; x19 = f64_bits
    mov edi, 0xD2800600; call a64_emit32  # mov x0, #48
    mov edi, HELPER_STR_ALLOC; call a64_helper_direct
    WORDS
    .long 0xAA0003F4         # x20 = str base (return)
    .long 0xAA0003E9         # x9 = dst cursor (matches .Larh_f64!)
    .long 0xAA1303EA         # x10 = f64_bits
    .long 0xD374FD41         # lsr x1, x10, #52
    .long 0x92402821         # and x1, x1, #0x7FF
    .long 0xF11FFC3F         # cmp x1, #0x7FF
    WORDS_END
    call a64_b_ne; push rax
    mov edi, 0xD374CD42; call a64_emit32
    mov edi, 2; call a64_emit_cbz_ph; push rax
    mov edi, 1; mov esi, 0x4E; call a64_mov_imm_store
    mov edi, 1; mov esi, 0x61; call a64_mov_imm_store
    mov edi, 1; mov esi, 0x4E; call a64_mov_imm_store
    call a64_emit_b_ph; push rax
    mov rdi, qword ptr [rsp + 8]; call a64_patch_b19_here
    mov edi, 0xF100015F; call a64_word_b_ge
    push rax
    mov edi, 1; mov esi, 0x2D; call a64_mov_imm_store
    pop rdi; call a64_patch_b19_here
    mov edi, 1; mov esi, 0x49; call a64_mov_imm_store
    mov edi, 1; mov esi, 0x6E; call a64_mov_imm_store
    mov edi, 1; mov esi, 0x66; call a64_mov_imm_store
    mov edi, 1; mov esi, 0x69; call a64_mov_imm_store
    mov edi, 1; mov esi, 0x6E; call a64_mov_imm_store
    mov edi, 1; mov esi, 0x69; call a64_mov_imm_store
    mov edi, 1; mov esi, 0x74; call a64_mov_imm_store
    mov edi, 1; mov esi, 0x79; call a64_mov_imm_store
    call a64_emit_b_ph; mov r13, rax
    pop r14
    pop rax
    pop rdi; call a64_patch_b19_here
    mov edi, 0xD37FF942; call a64_emit32
    mov edi, 2; call a64_emit_cbnz_ph; push rax
    mov edi, 1; mov esi, 0x30; call a64_mov_imm_store
    call a64_emit_b_ph; mov r15, rax
    pop rdi; call a64_patch_b19_here
    mov edi, 0xF100015F; call a64_word_b_ge
    push rax
    mov edi, 1; mov esi, 0x2D; call a64_mov_imm_store
    mov edi, 1; mov rsi, 0x7FFFFFFFFFFFFFFF; call a64_mov_imm64
    mov edi, 0x8A01014A; call a64_emit32
    pop rdi; call a64_patch_b19_here
    WORD_PAIR 0x9E670140, 0xD280000B
    mov edi, 0xD280000C; call a64_emit32
    mov edi, 1; mov rsi, 0x430C6BF526340000; call a64_mov_imm64
    WORD_PAIR 0x9E670021, 0x1E612000
    call a64_b_ge; push rax
    mov edi, 1; mov rsi, 0x3F1A36E2EB1C432D; call a64_mov_imm64
    WORD_PAIR 0x9E670021, 0x1E612000
    call a64_b_ge; push rax
    mov rdi, qword ptr [rsp + 8]; call a64_patch_b19_here
    mov edi, 0xD280002C; call a64_emit32
    mov edi, 1; mov rsi, 0x4024000000000000; call a64_mov_imm64; mov edi, 0x9E670021; call a64_emit32
    mov edi, 2; mov rsi, 0x3FF0000000000000; call a64_mov_imm64; mov edi, 0x9E670042; call a64_emit32
    mov edi, 3; mov rsi, 0x4202A05F20000000; call a64_mov_imm64; mov edi, 0x9E670063; call a64_emit32
    mov edi, 4; mov rsi, 0x3DDB7CDFD9D7BDBB; call a64_mov_imm64; mov edi, 0x9E670084; call a64_emit32
    push r13; push r14; push r15
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E632000; call a64_word_b_mi
    mov r14, rax
    WORD_PAIR 0x1E631800, 0x9100296B
    call a64_emit_b_ph; call a64_patch_b26_r13
    mov edi, r14d; call a64_patch_b19_here
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E612000; call a64_word_b_mi
    mov r14, rax
    WORD_PAIR 0x1E611800, 0x9100056B
    call a64_emit_b_ph; call a64_patch_b26_r13
    mov edi, r14d; call a64_patch_b19_here
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E642000; call a64_word_b_ge
    mov r14, rax
    WORD_PAIR 0x1E630800, 0xD100296B
    call a64_emit_b_ph; call a64_patch_b26_r13
    mov edi, r14d; call a64_patch_b19_here
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E622000; call a64_word_b_ge
    mov r14, rax
    WORD_PAIR 0x1E610800, 0xD100056B
    call a64_emit_b_ph; call a64_patch_b26_r13
    mov edi, r14d; call a64_patch_b19_here
    pop r15; pop r14; pop r13
    pop rdi; call a64_patch_b19_here
    pop rax
    WORD_PAIR 0x9E78000D, 0x9E6201A1
    mov edi, 0x1E613800; call a64_emit32
    mov edi, 1; mov rsi, 0x412E848000000000; call a64_mov_imm64; mov edi, 0x9E670021; call a64_emit32
    mov edi, 0x1E610800; call a64_emit32
    mov edi, 1; mov rsi, 0x3FE0000000000000; call a64_mov_imm64; mov edi, 0x9E670021; call a64_emit32
    WORD_PAIR 0x1E612800, 0x9E78000E
    mov edi, 1; mov esi, 1000000; call a64_mov_imm64
    mov edi, 0xEB0101DF; call a64_word_b_lt
    push rax
    WORD_PAIR 0xCB0101CE, 0x910005AD
    call a64_cbz_x12; push rax
    mov edi, 0xF10029BF; call a64_word_b_lt
    push rax
    WORD_PAIR 0xD280002D, 0xD280000E
    mov edi, 0x9100056B; call a64_emit32
    pop rdi; call a64_patch_b19_here
    pop rdi; call a64_patch_b19_here
    pop rdi; call a64_patch_b19_here
    push r13; push r14; push r15
    WORD_PAIR 0xD280014F, 0x910143E5
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    .long 0x9ACF09A3
    .long 0x9B0FB464
    .long 0x9100C084
    .long 0x381FFCA4
    .long 0xAA0303ED
    WORDS_END
    mov edi, 13; call a64_emit_cbnz_ph
    call a64_patch_b19_r13
    mov edi, 0x910143E6; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB0600BF; call a64_word_b_hs
    mov r14, rax
    WORD_PAIR 0x384014A1, 0x38001521
    call a64_emit_b_ph; call a64_patch_b26_r13
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 14; call a64_emit_cbz_ph; mov r15, rax
    mov edi, 1; mov esi, 0x2E; call a64_mov_imm_store
    WORD_PAIR 0x91001925, 0xD28000C6
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    .long 0x9ACF09C3
    .long 0x9B0FB864
    .long 0x9100C084
    .long 0x381FFCA4
    .long 0xAA0303EE
    .long 0xF10004C6
    WORDS_END
    call a64_b_ne; call a64_patch_b19_r13
    mov edi, 0x91001929; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0x385FF121, 0xF100C03F
    call a64_b_ne; mov r14, rax
    mov edi, 0xD1000529; call a64_word_b_to_r13
    mov edi, r14d; call a64_patch_b19_here
    mov edi, r15d; call a64_patch_b19_here
    call a64_cbz_x12; mov r15, rax
    mov edi, 1; mov esi, 0x65; call a64_mov_imm_store
    mov edi, 0xF100017F; call a64_word_b_ge
    push rax
    mov edi, 1; mov esi, 0x2D; call a64_mov_imm_store
    mov edi, 0xCB0B03EB; call a64_word_b
    push rax
    mov rdi, qword ptr [rsp + 8]; call a64_patch_b19_here
    mov edi, 1; mov esi, 0x2B; call a64_mov_imm_store
    pop rdi; call a64_patch_b26_here
    pop rax
    mov edi, 0xF100297F; call a64_word_b_hs
    push rax
    mov edi, 1; mov esi, 0x30; call a64_mov_imm_store
    pop rdi; call a64_patch_b19_here
    mov edi, 0x910143E5; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    .long 0x9ACF0963
    .long 0x9B0FAC64
    .long 0x9100C084
    .long 0x381FFCA4
    .long 0xAA0303EB
    WORDS_END
    mov edi, 11; call a64_emit_cbnz_ph; call a64_patch_b19_r13
    mov edi, 0x910143E6; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB0600BF; call a64_word_b_hs
    mov r14, rax
    WORD_PAIR 0x384014A1, 0x38001521
    call a64_emit_b_ph; call a64_patch_b26_r13
    mov edi, r14d; call a64_patch_b19_here
    mov edi, r15d; call a64_patch_b19_here
    pop r15; pop r14; pop r13
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b26
    mov edi, r13d; call a64_patch_b26
    mov edi, r15d; call a64_patch_b26
    WORD_PAIR 0x3900013F, 0xAA1403E0  # strb wzr, [x9] ; mov x0, x20
    mov edi, 0x910103FF; call a64_emit32  # add sp, sp, #64
    call a64_emit_net_epi

.Lash_parse_int:
    # --- HELPER_STR_PARSE_INT(x0=s, x1=min, x2=max, x3=is_u, x4=out_res) -> x0=out_res ---
    bt rbx, HELPER_STR_PARSE_INT
    jnc .Lash_end
    lea rdi, [rip + .La64_spi_inv]; mov esi, 15; call a64_add_rodata; mov r14d, eax
    lea rdi, [rip + .La64_spi_ovf]; mov esi, 16; call a64_add_rodata; mov r15d, eax
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_PARSE_INT * 8], rax
    sub rsp, 72
    # [rbp-48..-96] = pending b_inv/b_ovf patch offsets (below saved rbx..r15 at rbp-8..-40)
    WORD_PAIR 0xD2800009, 0x3940000A  # x9 = 0 (neg) ; ldrb w10, [x0]
    mov edi, 0xF100B55F; call a64_word_b_ne  # cmp x10, #45 ('-')
    push rax # b.ne chk_plus
    mov edi, 3; call a64_emit_cbnz_ph; mov qword ptr [rbp - 48], rax # inv1 (minus on unsigned)
    WORD_PAIR 0xD2800029, 0x91000400  # mov x9, #1 ; add x0, x0, #1
    call a64_emit_b_ph; push rax            # b after_sign
    # chk_plus:
    mov rdi, qword ptr [rsp + 8]; call a64_patch_b19_here
    mov edi, 0xF100AD5F; call a64_word_b_ne    # cmp x10, #43 ('+')
    push rax
    mov edi, 0x91000400; call a64_emit32    # add x0, x0, #1
    pop rdi; call a64_patch_b19_here
    pop rdi; call a64_patch_b26_here
    pop rax
    # Must have at least 1 digit
    WORD_PAIR 0x3940000A, 0xD100C14A  # ldrb w10, [x0] ; sub x10, x10, #'0'
    mov edi, 0xF100255F; call a64_word_b_hi  # cmp x10, #9
    mov qword ptr [rbp - 56], rax # inv2
    mov edi, 0xD280000B; call a64_emit32    # x11 = 0 (acc)
    mov edi, 12; mov rsi, 1844674407370955161; call a64_mov_imm64 # x12 = u64.MAX / 10
    mov edi, 0xD280014D; call a64_emit32    # x13 = 10
    mov r13, qword ptr [rip + g_code_len]   # digit loop
    mov edi, 0x3940000A; call a64_word_cbz_x10    # ldrb w10, [x0]
    push rax # cbz x10, done_digits
    WORD_PAIR 0xD100C14A, 0xF100255F  # sub x10, x10, #'0' ; cmp x10, #9
    call a64_b_hi; mov qword ptr [rbp - 64], rax # inv3
    mov edi, 0xEB0C017F; call a64_word_b_hi    # cmp x11, x12
    mov qword ptr [rbp - 72], rax # ovf1
    WORD_PAIR 0x9B0D7D6B, 0xAB0A016B  # mul x11, x11, x13 ; adds x11, x11, x10
    call a64_b_hs; mov qword ptr [rbp - 80], rax # ovf2 (b.cs)
    mov edi, 0x91000400; call a64_word_b_to_r13    # add x0, x0, #1
    # done_digits:
    pop rdi; call a64_patch_b19_here
    mov edi, 3; call a64_emit_cbnz_ph; push rax # is_u -> chk_pos
    call a64_cbnz_x9; push rax # neg -> chk_neg
    # chk_pos (both signed non-neg and unsigned compare acc <= max):
    mov rdi, qword ptr [rsp + 8]; call a64_patch_b19_here
    mov edi, 0xEB02017F; call a64_word_b_hi    # cmp x11, x2 (acc > max?)
    mov qword ptr [rbp - 88], rax # ovf3
    mov edi, 0xAA0B03E0; call a64_word_b    # mov x0, x11
    mov r13, rax        # b ok
    # chk_neg:
    pop rdi; call a64_patch_b19_here
    pop rax
    WORD_PAIR 0xCB0103EC, 0xEB0C017F  # neg x12, x1 (unsigned |min|) ; cmp x11, x12
    call a64_b_hi; mov qword ptr [rbp - 96], rax # ovf4
    mov edi, 0xCB0B03E0; call a64_emit32    # neg x0, x11
    # ok:
    mov edi, r13d; call a64_patch_b26_here
    WORD_PAIR 0xF900009F, 0xF9000480  # str xzr, [x4, #0] ; str x0, [x4, #8]
    WORD_PAIR 0xAA0403E0, 0xD65F03C0  # mov x0, x4 ; ret
    # err_inv:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19_here
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19_here
    WORD_PAIR 0xD2800029, 0xF9000089  # mov x9, #1 ; str x9, [x4, #0]
    mov edi, 9; mov esi, r14d; call a64_emit_adr_rodata
    WORD_PAIR 0xF9000489, 0xAA0403E0  # str x9, [x4, #8] ; mov x0, x4
    call a64_ret  # ret
    # err_ovf:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 72]; call a64_patch_b19
    mov edi, dword ptr [rbp - 80]; call a64_patch_b19_here
    mov edi, dword ptr [rbp - 88]; call a64_patch_b19_here
    mov edi, dword ptr [rbp - 96]; call a64_patch_b19_here
    WORD_PAIR 0xD2800029, 0xF9000089  # mov x9, #1 ; str x9, [x4, #0]
    mov edi, 9; mov esi, r15d; call a64_emit_adr_rodata
    WORD_PAIR 0xF9000489, 0xAA0403E0  # str x9, [x4, #8] ; mov x0, x4
    call a64_ret  # ret
    add rsp, 72

.Lash_end:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne .Lafo_posix_fsos
    mov rdi, rbx
    mov rsi, r12
    call a64_win_emit_fs_os_helpers
    jmp .Lavh_grow
