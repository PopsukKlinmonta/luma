// compiler/backend/arm64/regex_blob.s
// Pure-Assembly ARM64 NEON SIMD-Prefiltered Thompson NFA / Pike VM Regex Engine
// Zero libc, zero syscalls, zero heap during compilation, 100% PIC (0 relocations).
//
// Entry: _luma_a64_regex_start(x0=op, x1=pat, x2=text, x3=arg3, x4=alloc_fn, x5=vec_push_fn) -> x0
//   op 0: test(pat, text) -> bool (0|1)
//   op 1: find(pat, text, out_opt) -> out_opt (str?)
//   op 2: findIndex(pat, text, out_opt) -> out_opt (i64?)
//   op 3: count(pat, text) -> i64
//   op 4: findAll(pat, text, out_vec) -> out_vec (Vec<str>)
//   op 5: replace(pat, text, repl) -> str
//   op 6: replaceAll(pat, text, repl) -> str
//   op 7: split(pat, text, out_vec) -> out_vec (Vec<str>)
//
// Context layout at x19 (12288 bytes = 3 x 4KB pages on stack):
//   +0     .. +2047  : states[256]      (8B each: +0 op, +1 arg1, +2 arg2, +3 pad, +4 u16 out1, +6 u16 out2; up to 255 usable states)
//   +2048  .. +3071  : classes[32][32]  (32 x 256-bit charclass bitmaps)
//   +3072  .. +3199  : uclass_hdr[32]   (4B each: +0 u16 start, +2 u16 count into uranges)
//   +3200  .. +3711  : uranges[64]      (8B each: +0 u32 lo, +4 u32 hi Unicode codepoint ranges)
//   +3712  .. +3967  : lit_buf[4][64]   (up to 4 unescaped literals for SIMD prefilters)
//   +3968  .. +3999  : lit_lens[4]      (i64[4])
//   +4000  .. +4031  : pf_bytes[32]     (multi-first bytes OR [lo, span] OR flat_seq anchors OR class_idx)
//   +4096  .. +6143  : start_cur[256]   (i64 leftmost match start per active state)
//   +6144  .. +8191  : dead_from[256]   (i64 dead-state suffix watermark, lazily initialized when flags bit 5 is set)
//   +8192  .. +10239 : start_nxt[256]   (i64 leftmost match start for next step)
//   +10240 : op
//   +10248 : pat
//   +10256 : text
//   +10264 : arg3 (repl or out_ptr)
//   +10272 : alloc_fn
//   +10280 : vec_push_fn
//   +10288 : pat_len
//   +10296 : text_len
//   +10304 : nstates
//   +10312 : nclasses
//   +10320 : flags (bit0=icase, bit1=multiline, bit2=dotall, bit3=has_lazy, bit4=has_alt, bit5=has_dead)
//   +10328 : pf_mode (0=general, 1=pure_lit, 2=pure_alt_lit, 3=lit_prefix, 4=multi_first, 5=anchored, 6=range_first, 7=flat_seq, 8=class_first)
//   +10336 : pf_count
//   +10344 : pat_cur
//   +10352 : pat_end
//   +10360 : comp_err
//   +10368 : repl_len
//   +10376 : tmp0
//   +10384 : tmp1
//   +10392 : tmp2
//   +10400 : nuranges
//
// Opcodes:
//   0  = OP_MATCH
//   1  = OP_CHAR   (arg1=byte, arg2=icase, out1=next)
//   2  = OP_ANY    (arg1=dotall, out1=next, out2=ucont_chain)
//   3  = OP_CLASS  (arg1=class_idx, arg2=uflags[bit0=utf8_aware, bit1=negate_utf8], out1=next, out2=ucont_chain)
//   4  = OP_SPLIT  (out1=higher_priority_branch, out2=lower_priority_branch)
//   5  = OP_JMP    (out1=target)
//   6  = OP_BOL    (arg1=multiline, out1=next)
//   7  = OP_EOL    (arg1=multiline, out1=next)
//   8  = OP_WB     (out1=next)
//   9  = OP_NWB    (out1=next)
//   10 = OP_UCONT  (UTF-8 continuation byte 0x80..0xBF, out1=next)

// ============================================================================
// Shared Assembler Macros (deduplicated matching, anchor, and count helpers)
// ============================================================================

// Test if byte in \breg is ASCII word char [0-9A-Za-z_]; writes 0|1 to \outreg. Clobbers \tmp.
.macro IS_WORD_BYTE breg, outreg, tmp
    sub \tmp, \breg, #48
    cmp \tmp, #10
    b.lo .Liwb_1_\@
    orr \tmp, \breg, #32
    sub \tmp, \tmp, #97
    cmp \tmp, #26
    b.lo .Liwb_1_\@
    cmp \breg, #95
    b.eq .Liwb_1_\@
    mov \outreg, #0
    b .Liwb_d_\@
.Liwb_1_\@:
    mov \outreg, #1
.Liwb_d_\@:
.endm

// Shared consuming-state matcher (OP_CHAR=1, OP_ANY=2, OP_CLASS=3, OP_UCONT=10).
// Inputs: \sptr = &states[s], \opreg = state.op, \creg = byte text[pos], \posreg = pos, \lenreg = text_len.
// On match: writes destination state index to w14 and branches to \ok_lbl.
// On mismatch: branches to \fail_lbl.
// Clobbers: x8, x9, x14, x15, x16 (and saves/restores x0..x3, x10..x12 on cold UTF-8 class call).
.macro MATCH_CONSUMING sptr, opreg, creg, posreg, lenreg, ok_lbl, fail_lbl
    cmp \opreg, #1
    b.eq .Mmc_ch_\@
    cmp \opreg, #2
    b.eq .Mmc_any_\@
    cmp \opreg, #3
    b.eq .Mmc_cls_\@
    cmp \opreg, #10
    b.ne \fail_lbl
    // OP_UCONT (10): continuation byte 0x80..0xBF
    and w8, \creg, #0xC0
    cmp w8, #0x80
    b.ne \fail_lbl
    ldrh w14, [\sptr, #4]
    b \ok_lbl
.Mmc_ch_\@:
    ldrb w14, [\sptr, #1]
    cmp \creg, w14
    b.eq .Mmc_o1_\@
    ldrb w15, [\sptr, #2]
    cbz w15, \fail_lbl
    orr w8, w14, #32
    sub w8, w8, #97
    cmp w8, #26
    b.hs \fail_lbl
    eor w14, w14, #32
    cmp \creg, w14
    b.ne \fail_lbl
    b .Mmc_o1_\@
.Mmc_any_\@:
    cmp \creg, #0x80
    b.hs .Mmc_any_u8_\@
    ldrb w14, [\sptr, #1]           // dotall
    cbnz w14, .Mmc_o1_\@
    cmp \creg, #10                  // '\n'
    b.eq \fail_lbl
    b .Mmc_o1_\@
.Mmc_any_u8_\@:
    and w8, \creg, #0xC0
    cmp w8, #0x80                   // reject stray continuation byte
    b.eq \fail_lbl
    ldrh w14, [\sptr, #6]           // out2 = ucont3 (3 conts)
    cmp \creg, #0xE0
    b.lo .Mmc_u2_\@
    cmp \creg, #0xF0
    b.lo .Mmc_u3_\@
    cmp \creg, #0xF8
    b.lo \ok_lbl                    // 4-byte lead -> out2 + 0
    b \fail_lbl
.Mmc_u2_\@:
    add w14, w14, #2                // 2-byte lead -> out2 + 2 (1 cont)
    b \ok_lbl
.Mmc_u3_\@:
    add w14, w14, #1                // 3-byte lead -> out2 + 1 (2 conts)
    b \ok_lbl
.Mmc_cls_\@:
    ldrb w15, [\sptr, #2]           // uflags
    cbz w15, .Mmc_cls_bmp_\@
    cmp \creg, #0x80
    b.hs .Mmc_cls_u8_\@
.Mmc_cls_bmp_\@:
    ldrb w14, [\sptr, #1]           // class_idx
    add x15, x19, #2048
    add x15, x15, x14, lsl #5
    lsr w8, \creg, #3
    and w9, \creg, #7
    ldrb w16, [x15, x8]
    lsr w16, w16, w9
    tbz w16, #0, \fail_lbl
.Mmc_o1_\@:
    ldrh w14, [\sptr, #4]
    b \ok_lbl
.Mmc_cls_u8_\@:
    stp x0, x1, [sp, #-16]!
    stp x2, x3, [sp, #-16]!
    stp x4, x5, [sp, #-16]!
    stp x6, x7, [sp, #-16]!
    stp x10, x11, [sp, #-16]!
    stp x12, x30, [sp, #-16]!
    mov x0, \sptr
    mov x1, \posreg
    mov x2, \lenreg
    bl .Lr_match_uclass
    mov w14, w0
    ldp x12, x30, [sp], #16
    ldp x10, x11, [sp], #16
    ldp x6, x7, [sp], #16
    ldp x4, x5, [sp], #16
    ldp x2, x3, [sp], #16
    ldp x0, x1, [sp], #16
    cmp w14, #0
    b.lt \fail_lbl
    b \ok_lbl
.endm

// Shared anchor & word-boundary test (OP_BOL=6, OP_EOL=7, OP_WB=8, OP_NWB=9).
// Inputs: \sptr = &states[s], \opreg = state.op, \posreg = pos, \lenreg = text_len.
// Branches to \ok_lbl if assertion holds, else \fail_lbl.
// Clobbers: w4, w14, x15, x16, x17.
.macro CHECK_ANCHOR sptr, opreg, posreg, lenreg, ok_lbl, fail_lbl
    cmp \opreg, #6
    b.eq .Mca_bol_\@
    cmp \opreg, #7
    b.eq .Mca_eol_\@
    cmp \opreg, #8
    b.eq .Mca_wb_\@
    cmp \opreg, #9
    b.ne \fail_lbl
    mov w16, #0                     // want_diff = 0 (\B)
    b .Mca_wbc_\@
.Mca_bol_\@:
    cbz \posreg, \ok_lbl
    ldrb w14, [\sptr, #1]           // multiline
    cbz w14, \fail_lbl
    ldr x15, [x19, #10256]
    sub x16, \posreg, #1
    ldrb w14, [x15, x16]
    cmp w14, #10
    b.eq \ok_lbl
    b \fail_lbl
.Mca_eol_\@:
    cmp \posreg, \lenreg
    b.eq \ok_lbl
    ldrb w14, [\sptr, #1]           // multiline
    cbz w14, \fail_lbl
    ldr x15, [x19, #10256]
    ldrb w14, [x15, \posreg]
    cmp w14, #10
    b.eq \ok_lbl
    b \fail_lbl
.Mca_wb_\@:
    mov w16, #1                     // want_diff = 1 (\b)
.Mca_wbc_\@:
    ldr x15, [x19, #10256]
    mov w14, #0                     // left_is_word
    cbz \posreg, .Mca_wbr_\@
    sub x17, \posreg, #1
    ldrb w14, [x15, x17]
    IS_WORD_BYTE w14, w14, w4
.Mca_wbr_\@:
    mov w17, #0                     // right_is_word
    cmp \posreg, \lenreg
    b.hs .Mca_wbm_\@
    ldrb w17, [x15, \posreg]
    IS_WORD_BYTE w17, w17, w4
.Mca_wbm_\@:
    eor w14, w14, w17
    cmp w14, w16
    b.eq \ok_lbl
    b \fail_lbl
.endm

// Shared SWAR check for DDDD[a1]DD[a2]DD date pattern (a1, a2 already matched by NEON).
// Inputs: x9 = text + cand, w4=0x30303030, w5=0x46464646, w6=0x80808080.
.macro SWAR_CHECK_DATE fail_lbl
    ldr w0, [x9]                    // bytes 0..3
    sub w1, w0, w4
    add w2, w0, w5
    orr w1, w1, w2
    tst w1, w6
    b.ne \fail_lbl
    ldrh w0, [x9, #5]               // bytes 5..6
    ldrh w3, [x9, #8]               // bytes 8..9
    orr w0, w0, w3, lsl #16
    sub w1, w0, w4
    add w2, w0, w5
    orr w1, w1, w2
    tst w1, w6
    b.ne \fail_lbl
.endm

// Shared flat-sequence class bitmap test (w0=byte, x10=&states[x8]).
.macro FLATSEQ_CLASS_TEST fail_lbl
    ldrb w2, [x10, #1]
    add x3, x19, #2048
    add x3, x3, x2, lsl #5
    lsr w4, w0, #3
    and w5, w0, #7
    ldrb w6, [x3, x4]
    lsr w6, w6, w5
    tbz w6, #0, \fail_lbl
.endm

.text
.balign 4
.globl _luma_a64_regex_start
_luma_a64_regex_start:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!
    // Allocate 12288-byte context, probing every 4KB guard page in order
    sub sp, sp, #4096
    str xzr, [sp]
    sub sp, sp, #4096
    str xzr, [sp]
    sub sp, sp, #4096
    str xzr, [sp]
    mov x19, sp

    str x0, [x19, #10240]           // op
    str x1, [x19, #10248]           // pat
    str x2, [x19, #10256]           // text
    str x3, [x19, #10264]           // arg3
    str x4, [x19, #10272]           // alloc_fn
    str x5, [x19, #10280]           // vec_push_fn
    str xzr, [x19, #10304]          // nstates = 0
    str xzr, [x19, #10312]          // nclasses = 0
    str xzr, [x19, #10320]          // flags = 0
    str xzr, [x19, #10328]          // pf_mode = 0
    str xzr, [x19, #10336]          // pf_count = 0
    str xzr, [x19, #10360]          // comp_err = 0
    str xzr, [x19, #10400]          // nuranges = 0

    // Measure pat_len and text_len with NEON strlen
    mov x0, x1
    bl .Lr_strlen
    str x0, [x19, #10288]           // pat_len
    ldr x1, [x19, #10248]
    add x8, x1, x0
    str x1, [x19, #10344]           // pat_cur
    str x8, [x19, #10352]           // pat_end

    ldr x0, [x19, #10256]
    bl .Lr_strlen
    str x0, [x19, #10296]           // text_len

    // Pre-init out_opt / out_vec if applicable (so error path returns valid empty value)
    ldr x8, [x19, #10240]
    cmp x8, #1
    b.eq .Lr_init_opt
    cmp x8, #2
    b.eq .Lr_init_opt
    cmp x8, #4
    b.eq .Lr_init_vec
    cmp x8, #7
    b.eq .Lr_init_vec
    b .Lr_do_compile
.Lr_init_opt:
    ldr x9, [x19, #10264]
    stp xzr, xzr, [x9]
    b .Lr_do_compile
.Lr_init_vec:
    ldr x9, [x19, #10264]
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]

.Lr_do_compile:
    // Compile regex into NFA states + analyze multi-tier SIMD prefilter
    bl .Lr_compile
    ldr x8, [x19, #10360]
    cbnz x8, .Lr_comp_fail
    bl .Lr_analyze_pf

    // Dispatch operation
    ldr x8, [x19, #10240]
    cbz x8, .Lr_op_test
    cmp x8, #1
    b.eq .Lr_op_find
    cmp x8, #2
    b.eq .Lr_op_find_idx
    cmp x8, #3
    b.eq .Lr_op_count
    cmp x8, #4
    b.eq .Lr_op_find_all
    cmp x8, #5
    b.eq .Lr_op_replace
    cmp x8, #6
    b.eq .Lr_op_replace_all
    cmp x8, #7
    b.eq .Lr_op_split
    b .Lr_ret0

.Lr_comp_fail:
    ldr x8, [x19, #10240]
    cmp x8, #1
    b.eq .Lr_ret_arg3
    cmp x8, #2
    b.eq .Lr_ret_arg3
    cmp x8, #4
    b.eq .Lr_ret_arg3
    cmp x8, #7
    b.eq .Lr_ret_arg3
    cmp x8, #5
    b.eq .Lr_ret_text
    cmp x8, #6
    b.eq .Lr_ret_text
    b .Lr_ret0

.Lr_ret_text:
    ldr x0, [x19, #10256]
    b .Lr_exit
.Lr_ret_arg3:
    ldr x0, [x19, #10264]
    b .Lr_exit
.Lr_ret0:
    mov x0, #0
.Lr_exit:
    add sp, sp, #12288
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// Low-level Helpers: NEON strlen, memcpy, UTF-8 decode/step, hex, escape decoder
// ============================================================================
// .Lr_strlen(x0=s) -> x0=len (clobbers x8..x10, v0)
.Lr_strlen:
    mov x8, x0
    cbz x8, .Lrsl_zero
    and x9, x8, #15
    cbz x9, .Lrsl_vec
.Lrsl_al:
    ldrb w10, [x8]
    cbz w10, .Lrsl_done
    add x8, x8, #1
    tst x8, #15
    b.ne .Lrsl_al
.Lrsl_vec:
    ldr q0, [x8]
    cmeq v0.16b, v0.16b, #0
    shrn v0.8b, v0.8h, #4
    fmov x10, d0
    cbnz x10, .Lrsl_hit
    add x8, x8, #16
    b .Lrsl_vec
.Lrsl_hit:
    rbit x10, x10
    clz x10, x10
    add x8, x8, x10, lsr #2
.Lrsl_done:
    sub x0, x8, x0
    ret
.Lrsl_zero:
    mov x0, #0
    ret

// .Lr_memcpy(x0=dst, x1=src, x2=len) (clobbers x8..x11, q0)
.Lr_memcpy:
    cbz x2, .Lrmc_ret
    mov x8, x0
    mov x9, x1
    mov x10, x2
.Lrmc_16:
    cmp x10, #16
    b.lo .Lrmc_1
    ldr q0, [x9], #16
    str q0, [x8], #16
    sub x10, x10, #16
    b .Lrmc_16
.Lrmc_1:
    cbz x10, .Lrmc_ret
    ldrb w11, [x9], #1
    strb w11, [x8], #1
    sub x10, x10, #1
    b .Lrmc_1
.Lrmc_ret:
    ret

// .Lr_utf8_next(x0=pos) -> x0=next_pos (advances past one UTF-8 codepoint; clobbers x8..x10)
.Lr_utf8_next:
    ldr x8, [x19, #10256]           // text
    ldr x9, [x19, #10296]           // text_len
    add x0, x0, #1
.Lru8_l:
    cmp x0, x9
    b.hs .Lru8_ret
    ldrb w10, [x8, x0]
    and w10, w10, #0xC0
    cmp w10, #0x80
    b.ne .Lru8_ret
    add x0, x0, #1
    b .Lru8_l
.Lru8_ret:
    ret

// .Lr_decode_utf8(x0=ptr, x1=end) -> w0=cp, w1=len (0 if invalid/continuation/truncated)
// Clobbers x8..x12. Preserves x19..x28.
.Lr_decode_utf8:
    cmp x0, x1
    b.hs .Lrdu_bad
    ldrb w8, [x0]
    cmp w8, #0x80
    b.lo .Lrdu_1
    cmp w8, #0xC2
    b.lo .Lrdu_bad
    cmp w8, #0xF4
    b.hi .Lrdu_bad
    sub x9, x1, x0                  // avail
    cmp w8, #0xE0
    b.lo .Lrdu_2
    cmp w8, #0xF0
    b.lo .Lrdu_3
    // 4-byte UTF-8
    cmp x9, #4
    b.lo .Lrdu_bad
    ldrb w10, [x0, #1]
    and w11, w10, #0xC0
    cmp w11, #0x80
    b.ne .Lrdu_bad
    ldrb w11, [x0, #2]
    and w12, w11, #0xC0
    cmp w12, #0x80
    b.ne .Lrdu_bad
    ldrb w12, [x0, #3]
    and w9, w12, #0xC0
    cmp w9, #0x80
    b.ne .Lrdu_bad
    and w8, w8, #0x07
    and w10, w10, #0x3F
    and w11, w11, #0x3F
    and w12, w12, #0x3F
    lsl w0, w8, #18
    orr w0, w0, w10, lsl #12
    orr w0, w0, w11, lsl #6
    orr w0, w0, w12
    movz w9, #0x0FFF
    movk w9, #0x10, lsl #16         // 0x10FFFF
    cmp w0, w9
    b.hi .Lrdu_bad
    mov w1, #4
    ret
.Lrdu_3:
    cmp x9, #3
    b.lo .Lrdu_bad
    ldrb w10, [x0, #1]
    and w11, w10, #0xC0
    cmp w11, #0x80
    b.ne .Lrdu_bad
    ldrb w11, [x0, #2]
    and w12, w11, #0xC0
    cmp w12, #0x80
    b.ne .Lrdu_bad
    and w8, w8, #0x0F
    and w10, w10, #0x3F
    and w11, w11, #0x3F
    lsl w0, w8, #12
    orr w0, w0, w10, lsl #6
    orr w0, w0, w11
    mov w1, #3
    ret
.Lrdu_2:
    cmp x9, #2
    b.lo .Lrdu_bad
    ldrb w10, [x0, #1]
    and w11, w10, #0xC0
    cmp w11, #0x80
    b.ne .Lrdu_bad
    and w8, w8, #0x1F
    and w10, w10, #0x3F
    lsl w0, w8, #6
    orr w0, w0, w10
    mov w1, #2
    ret
.Lrdu_1:
    mov w0, w8
    mov w1, #1
    ret
.Lrdu_bad:
    mov w0, #0
    mov w1, #0
    ret

// .Lr_match_uclass(x0=state_ptr, x1=pos, x2=text_len) -> w0=dst_state (-1 on fail)
// Evaluates UTF-8 codepoint class membership for bytes >= 0x80. Preserves x19..x28.
.Lr_match_uclass:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    mov x20, x0                     // state_ptr
    ldr x8, [x19, #10256]           // text
    add x0, x8, x1                  // text + pos
    add x1, x8, x2                  // text + text_len
    bl .Lr_decode_utf8              // w0 = cp, w1 = ulen
    cmp w1, #2
    b.lo .Lrmuc_fail
    mov w21, w1                     // save ulen (2..4)
    ldrb w8, [x20, #1]              // class_idx
    ldrb w9, [x20, #2]              // uflags (bit1 = negate_utf8)
    add x10, x19, #3072             // uclass_hdr
    add x10, x10, x8, lsl #2
    ldrh w11, [x10, #0]             // u_start
    ldrh w12, [x10, #2]             // u_count
    mov w13, #0                     // found = 0
    add x14, x19, #3200             // uranges
    add x14, x14, x11, lsl #3
    mov w15, #0
.Lrmuc_l:
    cmp w15, w12
    b.hs .Lrmuc_chk
    ldr w16, [x14, #0]              // lo
    ldr w17, [x14, #4]              // hi
    add x14, x14, #8
    cmp w0, w16
    b.lo .Lrmuc_nx
    cmp w0, w17
    b.hi .Lrmuc_nx
    mov w13, #1
    b .Lrmuc_chk
.Lrmuc_nx:
    add w15, w15, #1
    b .Lrmuc_l
.Lrmuc_chk:
    ubfx w9, w9, #1, #1             // negate
    eor w13, w13, w9
    cbz w13, .Lrmuc_fail
    ldrh w0, [x20, #6]              // out2 = ucont3
    mov w8, #4
    sub w8, w8, w21                 // 4 - ulen: 2->+2, 3->+1, 4->+0
    add w0, w0, w8
    b .Lrmuc_ret
.Lrmuc_fail:
    mov w0, #-1
.Lrmuc_ret:
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lr_hex_val(w0=ch) -> w0=0..15 or -1
.Lr_hex_val:
    sub w8, w0, #48
    cmp w8, #10
    b.lo .Lrhv_ok
    orr w8, w0, #32
    sub w8, w8, #97
    cmp w8, #6
    b.lo .Lrhv_af
    mov w0, #-1
    ret
.Lrhv_af:
    add w8, w8, #10
.Lrhv_ok:
    mov w0, w8
    ret

// .Lr_parse_esc(): unified escape decoder (pat_cur points right after '\\')
// Output: w0 = kind (0=byte in w1, 1=predef class letter in w1, 2=\b (w1=8), 3=\B, 4=\A, 5=\z, -1=error)
// Advances [x19, #10344]. Preserves x19..x28.
.Lr_parse_esc:
    stp x29, x30, [sp, #-16]!
    stp x20, xzr, [sp, #-16]!
    ldr x8, [x19, #10344]
    ldr x9, [x19, #10352]
    cmp x8, x9
    b.hs .Lrpesc_err
    ldrb w10, [x8]
    add x8, x8, #1
    str x8, [x19, #10344]
    cmp w10, #100                   // \d
    b.eq .Lrpesc_cls
    cmp w10, #68                    // \D
    b.eq .Lrpesc_cls
    cmp w10, #119                   // \w
    b.eq .Lrpesc_cls
    cmp w10, #87                    // \W
    b.eq .Lrpesc_cls
    cmp w10, #115                   // \s
    b.eq .Lrpesc_cls
    cmp w10, #83                    // \S
    b.eq .Lrpesc_cls
    cmp w10, #98                    // \b
    b.eq .Lrpesc_wb
    cmp w10, #66                    // \B
    b.eq .Lrpesc_nwb
    cmp w10, #65                    // \A
    b.eq .Lrpesc_bol
    cmp w10, #122                   // \z
    b.eq .Lrpesc_eol
    cmp w10, #110                   // \n
    b.ne 1f
    mov w1, #10
    b .Lrpesc_byte
1:  cmp w10, #114                   // \r
    b.ne 2f
    mov w1, #13
    b .Lrpesc_byte
2:  cmp w10, #116                   // \t
    b.ne 3f
    mov w1, #9
    b .Lrpesc_byte
3:  cmp w10, #102                   // \f
    b.ne 4f
    mov w1, #12
    b .Lrpesc_byte
4:  cmp w10, #118                   // \v
    b.ne 5f
    mov w1, #11
    b .Lrpesc_byte
5:  cmp w10, #120                   // \xHH
    b.ne 6f
    sub x11, x9, x8
    cmp x11, #2
    b.lo .Lrpesc_err
    ldrb w0, [x8]
    bl .Lr_hex_val
    cmp w0, #0
    b.lt .Lrpesc_err
    lsl w20, w0, #4
    ldr x8, [x19, #10344]
    ldrb w0, [x8, #1]
    bl .Lr_hex_val
    cmp w0, #0
    b.lt .Lrpesc_err
    orr w1, w20, w0
    ldr x8, [x19, #10344]
    add x8, x8, #2
    str x8, [x19, #10344]
    b .Lrpesc_byte
6:  // Reject unknown escaped ASCII letters [A-Za-z] and digits [0-9] (#185)
    sub w11, w10, #48
    cmp w11, #10
    b.lo .Lrpesc_err
    orr w11, w10, #32
    sub w11, w11, #97
    cmp w11, #26
    b.lo .Lrpesc_err
    mov w1, w10
.Lrpesc_byte:
    mov w0, #0
    b .Lrpesc_ret
.Lrpesc_cls:
    mov w0, #1
    mov w1, w10
    b .Lrpesc_ret
.Lrpesc_wb:
    mov w0, #2
    mov w1, #8                      // backspace inside [...]
    b .Lrpesc_ret
.Lrpesc_nwb:
    mov w0, #3
    mov w1, #0
    b .Lrpesc_ret
.Lrpesc_bol:
    mov w0, #4
    mov w1, #0
    b .Lrpesc_ret
.Lrpesc_eol:
    mov w0, #5
    mov w1, #0
    b .Lrpesc_ret
.Lrpesc_err:
    mov w0, #-1
    mov w1, #0
.Lrpesc_ret:
    ldp x20, xzr, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lr_set_class_bit(x0=class_ptr, w1=byte, w2=icase)
.Lr_set_class_bit:
    and w8, w1, #255
    lsr w9, w8, #3
    and w10, w8, #7
    mov w11, #1
    lsl w11, w11, w10
    ldrb w12, [x0, x9]
    orr w12, w12, w11
    strb w12, [x0, x9]
    cbz w2, .Lrscb_ret
    orr w13, w8, #32
    sub w14, w13, #97
    cmp w14, #26
    b.hs .Lrscb_ret
    eor w8, w8, #32
    lsr w9, w8, #3
    and w10, w8, #7
    mov w11, #1
    lsl w11, w11, w10
    ldrb w12, [x0, x9]
    orr w12, w12, w11
    strb w12, [x0, x9]
.Lrscb_ret:
    ret

// .Lr_add_urange(w0=lo, w1=hi): appends Unicode range to uranges[64]
.Lr_add_urange:
    ldr x8, [x19, #10400]           // nuranges
    cmp x8, #64
    b.hs .Lrau_err
    add x9, x19, #3200
    add x9, x9, x8, lsl #3
    str w0, [x9, #0]
    str w1, [x9, #4]
    add x8, x8, #1
    str x8, [x19, #10400]
    ret
.Lrau_err:
    mov x8, #1
    str x8, [x19, #10360]
    ret

// .Lr_intern_class(x0=tmp_bmp_ptr, w1=u_start, w2=u_count) -> w0=class_idx (or -1 on overflow)
.Lr_intern_class:
    ldr x8, [x19, #10312]           // nclasses
    cbnz w2, .Lric_new              // classes with Unicode ranges are stored directly
    mov x9, #0
.Lric_dup:
    cmp x9, x8
    b.hs .Lric_new
    add x10, x19, #3072             // uclass_hdr
    add x10, x10, x9, lsl #2
    ldrh w11, [x10, #2]             // count
    cbnz w11, .Lric_nx
    add x10, x19, #2048
    add x10, x10, x9, lsl #5
    ldp x12, x13, [x10]
    ldp x14, x15, [x0]
    cmp x12, x14
    b.ne .Lric_nx
    cmp x13, x15
    b.ne .Lric_nx
    ldp x12, x13, [x10, #16]
    ldp x14, x15, [x0, #16]
    cmp x12, x14
    b.ne .Lric_nx
    cmp x13, x15
    b.ne .Lric_nx
    mov w0, w9
    ret
.Lric_nx:
    add x9, x9, #1
    b .Lric_dup
.Lric_new:
    cmp x8, #32
    b.hs .Lric_err
    add x10, x19, #2048
    add x10, x10, x8, lsl #5
    ldp x12, x13, [x0]
    stp x12, x13, [x10]
    ldp x12, x13, [x0, #16]
    stp x12, x13, [x10, #16]
    add x10, x19, #3072
    add x10, x10, x8, lsl #2
    strh w1, [x10, #0]
    strh w2, [x10, #2]
    mov w0, w8
    add x8, x8, #1
    str x8, [x19, #10312]
    ret
.Lric_err:
    mov x8, #1
    str x8, [x19, #10360]
    mov w0, #-1
    ret

// .Lr_fill_predef_class(x0=class_ptr, w1=letter 'd','D','w','W','s','S')
// Constant 32-byte bitmaps ORed in 2x128-bit NEON ops.
.Lr_fill_predef_class:
    adr x9, .Lr_predef_tbl
    cmp w1, #100                    // 'd'
    b.eq .Lfpc_or
    cmp w1, #68                     // 'D'
    b.eq .Lfpc_D
    cmp w1, #119                    // 'w'
    b.eq .Lfpc_w
    cmp w1, #87                     // 'W'
    b.eq .Lfpc_W
    cmp w1, #115                    // 's'
    b.eq .Lfpc_s
    add x9, x9, #160                // 'S'
    b .Lfpc_or
.Lfpc_D:
    add x9, x9, #32
    b .Lfpc_or
.Lfpc_w:
    add x9, x9, #64
    b .Lfpc_or
.Lfpc_W:
    add x9, x9, #96
    b .Lfpc_or
.Lfpc_s:
    add x9, x9, #128
.Lfpc_or:
    ldp q0, q1, [x9]
    ldp q2, q3, [x0]
    orr v2.16b, v2.16b, v0.16b
    orr v3.16b, v3.16b, v1.16b
    stp q2, q3, [x0]
    ret
.p2align 4
.Lr_predef_tbl:
    // \d (0..31)
    .quad 0x03FF000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
    // \D (32..63)
    .quad 0xFC00FFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF
    // \w (64..95)
    .quad 0x03FF000000000000, 0x07FFFFFE87FFFFFE, 0x0000000000000000, 0x0000000000000000
    // \W (96..127)
    .quad 0xFC00FFFFFFFFFFFF, 0xF800000178000001, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF
    // \s (128..159)
    .quad 0x0000000100003E00, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000
    // \S (160..191)
    .quad 0xFFFFFFFEFFFFC1FF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF

// ============================================================================
// Regex Compiler (Recursive Descent -> 255-State NFA on stack)
// ============================================================================
// .Lr_emit(w0=op, w1=arg1, w2=arg2, w3=out1, w4=out2) -> w0=state_idx (or -1 on overflow)
.Lr_emit:
    ldr x8, [x19, #10304]
    cmp x8, #255
    b.hs .Lrem_full
    add x9, x19, x8, lsl #3
    strb w0, [x9, #0]
    strb w1, [x9, #1]
    strb w2, [x9, #2]
    strb wzr, [x9, #3]
    strh w3, [x9, #4]
    strh w4, [x9, #6]
    mov x0, x8
    add x8, x8, #1
    str x8, [x19, #10304]
    ret
.Lrem_full:
    mov x8, #1
    str x8, [x19, #10360]
    mov x0, #-1
    ret

// .Lr_emit_utf8_tail(): emits 3 chained OP_UCONT states (ucont3 -> ucont2 -> ucont1 -> next)
.Lr_emit_utf8_tail:
    stp x29, x30, [sp, #-16]!
    ldr x8, [x19, #10304]
    add w3, w8, #1
    mov w0, #10
    mov w1, #0
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    ldr x8, [x19, #10304]
    add w3, w8, #1
    mov w0, #10
    mov w1, #0
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    ldr x8, [x19, #10304]
    add w3, w8, #1
    mov w0, #10
    mov w1, #0
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    ldp x29, x30, [sp], #16
    ret

// .Lr_shift_states(x0=a0, x1=a1): shifts states[a0..a1-1] to [a0+1..a1], relocates out1/out2 in [a0..a1] by +1
.Lr_shift_states:
    ldr x8, [x19, #10304]
    cmp x8, #255
    b.hs .Lrsh_err
    mov x9, x1
.Lrsh_l:
    cmp x9, x0
    b.ls .Lrsh_done
    sub x9, x9, #1
    add x10, x19, x9, lsl #3
    ldr x11, [x10]
    ubfx x12, x11, #32, #16
    cmp x12, x0
    b.lo .Lrsh_o2
    cmp x12, x1
    b.hi .Lrsh_o2
    add x12, x12, #1
    bfi x11, x12, #32, #16
.Lrsh_o2:
    ubfx x12, x11, #48, #16
    cmp x12, x0
    b.lo .Lrsh_st
    cmp x12, x1
    b.hi .Lrsh_st
    add x12, x12, #1
    bfi x11, x12, #48, #16
.Lrsh_st:
    str x11, [x10, #8]
    b .Lrsh_l
.Lrsh_done:
    add x8, x8, #1
    str x8, [x19, #10304]
    ret
.Lrsh_err:
    mov x8, #1
    str x8, [x19, #10360]
    ret

// .Lr_clone_states(x0=a0, x1=a1) -> x0=new_start (clones [a0..a1-1] to nstates, relocates out1/out2 in [a0..a1])
.Lr_clone_states:
    ldr x8, [x19, #10304]           // dst_start = nstates
    sub x9, x1, x0                  // count = a1 - a0
    add x10, x8, x9
    cmp x10, #255
    b.hs .Lrcl_err
    sub x13, x8, x0                 // delta = dst_start - a0
    mov x14, #0
.Lrcl_l:
    cmp x14, x9
    b.hs .Lrcl_done
    add x11, x0, x14
    add x11, x19, x11, lsl #3
    ldr x12, [x11]
    ubfx x15, x12, #32, #16
    cmp x15, x0
    b.lo .Lrcl_o2
    cmp x15, x1
    b.hi .Lrcl_o2
    add x15, x15, x13
    bfi x12, x15, #32, #16
.Lrcl_o2:
    ubfx x15, x12, #48, #16
    cmp x15, x0
    b.lo .Lrcl_st
    cmp x15, x1
    b.hi .Lrcl_st
    add x15, x15, x13
    bfi x12, x15, #48, #16
.Lrcl_st:
    add x11, x8, x14
    add x11, x19, x11, lsl #3
    str x12, [x11]
    add x14, x14, #1
    b .Lrcl_l
.Lrcl_done:
    str x10, [x19, #10304]
    mov x0, x8
    ret
.Lrcl_err:
    mov x8, #1
    str x8, [x19, #10360]
    mov x0, x8
    ret

// .Lr_compile(): parses inline flags (?ims), compiles expr, emits OP_MATCH
.Lr_compile:
    stp x29, x30, [sp, #-16]!
    ldr x8, [x19, #10344]           // pat_cur
    ldr x9, [x19, #10352]           // pat_end
    sub x10, x9, x8
    cmp x10, #3
    b.lo .Lrc_go
    ldrb w11, [x8]
    cmp w11, #40                    // '('
    b.ne .Lrc_go
    ldrb w11, [x8, #1]
    cmp w11, #63                    // '?'
    b.ne .Lrc_go
    add x12, x8, #2
    mov x13, #0                     // candidate flags
.Lrc_fl:
    cmp x12, x9
    b.hs .Lrc_go
    ldrb w11, [x12]
    cmp w11, #41                    // ')'
    b.eq .Lrc_fl_ok
    cmp w11, #105                   // 'i'
    b.eq .Lrc_fi
    cmp w11, #109                   // 'm'
    b.eq .Lrc_fm
    cmp w11, #115                   // 's'
    b.eq .Lrc_fs
    b .Lrc_go                       // not a pure flag group (e.g. "(?:")
.Lrc_fi:
    orr x13, x13, #1
    add x12, x12, #1
    b .Lrc_fl
.Lrc_fm:
    orr x13, x13, #2
    add x12, x12, #1
    b .Lrc_fl
.Lrc_fs:
    orr x13, x13, #4
    add x12, x12, #1
    b .Lrc_fl
.Lrc_fl_ok:
    str x13, [x19, #10320]          // flags
    add x12, x12, #1
    str x12, [x19, #10344]          // advance pat_cur past "(?ims)"
.Lrc_go:
    bl .Lr_parse_expr
    ldr x8, [x19, #10360]
    cbnz x8, .Lrc_ret
    // Must have consumed entire pattern
    ldr x8, [x19, #10344]
    ldr x9, [x19, #10352]
    cmp x8, x9
    b.ne .Lrc_err
    // Emit OP_MATCH
    mov w0, #0
    mov w1, #0
    mov w2, #0
    mov w3, #0xFFFF
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrc_ret
.Lrc_err:
    mov x8, #1
    str x8, [x19, #10360]
.Lrc_ret:
    ldp x29, x30, [sp], #16
    ret

// .Lr_parse_expr(): branch ('|' branch)*
// Chains open end-of-branch OP_JMP states through out1 (unlimited branches, 0 stack array!).
.Lr_parse_expr:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    ldr x20, [x19, #10304]          // b0 = start of first branch
    bl .Lr_parse_branch
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpe_ret
    ldr x8, [x19, #10344]
    ldr x9, [x19, #10352]
    cmp x8, x9
    b.hs .Lrpe_ret
    ldrb w10, [x8]
    cmp w10, #124                   // '|'
    b.ne .Lrpe_ret

    // Alternation! Set has_alt (bit 4) so NFA uses leftmost-first Pike VM (#188).
    ldr x8, [x19, #10320]
    orr x8, x8, #16
    str x8, [x19, #10320]
    mov x21, #0xFFFF                // jmp_head = sentinel
.Lrpe_alt:
    // Shift current branch [x20..nstates-1] up by 1 so SPLIT lives at x20
    mov x0, x20
    ldr x1, [x19, #10304]
    bl .Lr_shift_states
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpe_ret
    // Emit OP_JMP at end of this branch, chaining its out1 to previous jmp_head
    mov w0, #5                      // OP_JMP
    mov w1, #0
    mov w2, #0
    mov w3, w21
    mov w4, #0xFFFF
    bl .Lr_emit
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpe_ret
    mov x21, x0                     // jmp_head = new OP_JMP index
    // Fill SPLIT at x20: out1 = x20 + 1 (first branch), out2 = nstates (next branch)
    ldr x23, [x19, #10304]
    add x10, x19, x20, lsl #3
    mov w11, #4                     // OP_SPLIT
    strb w11, [x10, #0]
    strb wzr, [x10, #1]
    strb wzr, [x10, #2]
    strb wzr, [x10, #3]
    add w12, w20, #1
    strh w12, [x10, #4]
    strh w23, [x10, #6]

    // Consume '|' and parse next branch
    ldr x8, [x19, #10344]
    add x8, x8, #1
    str x8, [x19, #10344]
    mov x20, x23
    bl .Lr_parse_branch
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpe_ret
    ldr x8, [x19, #10344]
    ldr x9, [x19, #10352]
    cmp x8, x9
    b.hs .Lrpe_patch
    ldrb w10, [x8]
    cmp w10, #124                   // '|'
    b.eq .Lrpe_alt

.Lrpe_patch:
    // Walk linked chain of end-of-branch OP_JMPs and patch out1 = nstates
    ldr x12, [x19, #10304]
.Lrpe_pl:
    mov w8, #0xFFFF
    cmp x21, x8
    b.eq .Lrpe_ret
    add x15, x19, x21, lsl #3
    ldrh w14, [x15, #4]             // next in chain
    strh w12, [x15, #4]             // patch to join point
    mov x21, x14
    b .Lrpe_pl

.Lrpe_ret:
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lr_parse_branch(): piece* until end, '|', or ')'
.Lr_parse_branch:
    stp x29, x30, [sp, #-16]!
.Lrpb_l:
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpb_ret
    ldr x8, [x19, #10344]
    ldr x9, [x19, #10352]
    cmp x8, x9
    b.hs .Lrpb_ret
    ldrb w10, [x8]
    cmp w10, #124                   // '|'
    b.eq .Lrpb_ret
    cmp w10, #41                    // ')'
    b.eq .Lrpb_ret
    bl .Lr_parse_piece
    b .Lrpb_l
.Lrpb_ret:
    ldp x29, x30, [sp], #16
    ret

// .Lr_parse_brace(): parses {n}, {n,}, or {n,m} when [pat_cur] == '{'.
// Output: w0 = 0 (not a brace quantifier; pat_cur unchanged), 1 (valid; pat_cur past '}', x1=min_n, x2=max_m or -1), -1 (error; comp_err=1).
// Preserves x19..x28.
.Lr_parse_brace:
    ldr x8, [x19, #10344]
    ldr x9, [x19, #10352]
    add x11, x8, #1                 // p = after '{'
    mov x12, #0                     // min_n = 0
    mov x14, #0                     // has_d1
.Lrbr_n1:
    cmp x11, x9
    b.hs .Lrbr_none
    ldrb w10, [x11]
    sub w15, w10, #48
    cmp w15, #10
    b.hs .Lrbr_c1
    mov x16, #10
    mul x12, x12, x16
    add x12, x12, x15
    mov x14, #1
    add x11, x11, #1
    cmp x12, #250
    b.hi .Lrbr_err
    b .Lrbr_n1
.Lrbr_c1:
    cbz x14, .Lrbr_none
    mov x13, x12                    // max_m = min_n
    cmp w10, #125                   // '}'
    b.eq .Lrbr_ok
    cmp w10, #44                    // ','
    b.ne .Lrbr_none
    add x11, x11, #1
    cmp x11, x9
    b.hs .Lrbr_none
    ldrb w10, [x11]
    cmp w10, #125                   // '{n,}' unbounded
    b.eq .Lrbr_unb
    mov x13, #0
    mov x14, #0
.Lrbr_n2:
    cmp x11, x9
    b.hs .Lrbr_none
    ldrb w10, [x11]
    sub w15, w10, #48
    cmp w15, #10
    b.hs .Lrbr_c2
    mov x16, #10
    mul x13, x13, x16
    add x13, x13, x15
    mov x14, #1
    add x11, x11, #1
    cmp x13, #250
    b.hi .Lrbr_err
    b .Lrbr_n2
.Lrbr_c2:
    cbz x14, .Lrbr_none
    cmp w10, #125                   // '}'
    b.ne .Lrbr_none
    cmp x13, x12
    b.lo .Lrbr_err
    b .Lrbr_ok
.Lrbr_unb:
    mov x13, #-1
.Lrbr_ok:
    add x11, x11, #1                // consume '}'
    str x11, [x19, #10344]
    mov w0, #1
    mov x1, x12
    mov x2, x13
    ret
.Lrbr_none:
    mov w0, #0
    ret
.Lrbr_err:
    mov x8, #1
    str x8, [x19, #10360]
    mov w0, #-1
    ret

// .Lr_chk_lazy() -> w0=0|1 (consumes '?' if present and sets flags bit 3)
.Lr_chk_lazy:
    ldr x8, [x19, #10344]
    ldr x9, [x19, #10352]
    cmp x8, x9
    b.hs .Lrclz_0
    ldrb w10, [x8]
    cmp w10, #63                    // '?'
    b.ne .Lrclz_0
    add x8, x8, #1
    str x8, [x19, #10344]
    ldr x11, [x19, #10320]
    orr x11, x11, #8                // has_lazy
    str x11, [x19, #10320]
    mov w0, #1
    ret
.Lrclz_0:
    mov w0, #0
    ret

// .Lr_chk_second_quant(): rejects a second quantifier directly following one (#185)
.Lr_chk_second_quant:
    stp x29, x30, [sp, #-16]!
    ldr x8, [x19, #10344]
    ldr x9, [x19, #10352]
    cmp x8, x9
    b.hs .Lrcsq_ret
    ldrb w10, [x8]
    cmp w10, #42                    // '*'
    b.eq .Lrcsq_err
    cmp w10, #43                    // '+'
    b.eq .Lrcsq_err
    cmp w10, #63                    // '?'
    b.eq .Lrcsq_err
    cmp w10, #123                   // '{'
    b.ne .Lrcsq_ret
    bl .Lr_parse_brace
    cbz w0, .Lrcsq_ret              // literal '{' (e.g. x*{foo}) is allowed
.Lrcsq_err:
    mov x8, #1
    str x8, [x19, #10360]
.Lrcsq_ret:
    ldp x29, x30, [sp], #16
    ret

// .Lr_parse_piece(): atom followed by optional quantifier (*, +, ?, {n,m}) and optional lazy '?'
.Lr_parse_piece:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    ldr x20, [x19, #10304]          // a0 = start of atom
    bl .Lr_parse_atom
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpp_ret
    ldr x21, [x19, #10304]          // a1 = end of atom

    // Check for quantifier even when atom is empty (a0 == a1, #378)
    ldr x8, [x19, #10344]
    ldr x9, [x19, #10352]
    cmp x8, x9
    b.hs .Lrpp_ret
    ldrb w10, [x8]
    cmp w10, #42                    // '*'
    b.eq .Lrpp_star
    cmp w10, #43                    // '+'
    b.eq .Lrpp_plus
    cmp w10, #63                    // '?'
    b.eq .Lrpp_quest
    cmp w10, #123                   // '{'
    b.eq .Lrpp_brace
    b .Lrpp_ret

.Lrpp_empty_q:
    // Empty atom quantified by *, +, ?, or valid {n,m}: consume optional lazy '?' and reject double quantifiers.
    ldr x8, [x19, #10344]
    ldr x9, [x19, #10352]
    cmp x8, x9
    b.hs .Lrpp_ret
    ldrb w10, [x8]
    cmp w10, #63                    // optional lazy '?'
    b.ne 1f
    add x8, x8, #1
    str x8, [x19, #10344]
1:  bl .Lr_chk_second_quant
    b .Lrpp_ret

.Lrpp_star:
    add x8, x8, #1
    str x8, [x19, #10344]
    cmp x20, x21
    b.eq .Lrpp_empty_q
    bl .Lr_chk_lazy
    mov w22, w0
    bl .Lr_chk_second_quant
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpp_ret
    // Shift [a0..a1-1] up by 1 -> SPLIT at a0, atom at [a0+1..a1], JMP(a0) at a1+1
    mov x0, x20
    mov x1, x21
    bl .Lr_shift_states
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpp_ret
    mov w0, #5                      // OP_JMP
    mov w1, #0
    mov w2, #0
    mov w3, w20
    mov w4, #0xFFFF
    bl .Lr_emit
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpp_ret
    // Write SPLIT at a0: greedy out1=a0+1, out2=nstates; lazy out1=nstates, out2=a0+1
    ldr x12, [x19, #10304]
    add x10, x19, x20, lsl #3
    mov w11, #4
    strb w11, [x10, #0]
    strb wzr, [x10, #1]
    strb wzr, [x10, #2]
    strb wzr, [x10, #3]
    add w13, w20, #1
    cbnz w22, .Lrpp_s_lz
    strh w13, [x10, #4]
    strh w12, [x10, #6]
    b .Lrpp_ret
.Lrpp_s_lz:
    strh w12, [x10, #4]
    strh w13, [x10, #6]
    b .Lrpp_ret

.Lrpp_plus:
    add x8, x8, #1
    str x8, [x19, #10344]
    cmp x20, x21
    b.eq .Lrpp_empty_q
    bl .Lr_chk_lazy
    mov w22, w0
    bl .Lr_chk_second_quant
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpp_ret
    // Append SPLIT at a1: greedy out1=a0, out2=a1+1; lazy out1=a1+1, out2=a0
    mov w0, #4
    mov w1, #0
    mov w2, #0
    add w13, w21, #1
    cbnz w22, .Lrpp_p_lz
    mov w3, w20
    mov w4, w13
    bl .Lr_emit
    b .Lrpp_ret
.Lrpp_p_lz:
    mov w3, w13
    mov w4, w20
    bl .Lr_emit
    b .Lrpp_ret

.Lrpp_quest:
    add x8, x8, #1
    str x8, [x19, #10344]
    cmp x20, x21
    b.eq .Lrpp_empty_q
    bl .Lr_chk_lazy
    mov w22, w0
    bl .Lr_chk_second_quant
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpp_ret
    // Shift [a0..a1-1] up by 1 -> SPLIT at a0, atom at [a0+1..a1], exit at nstates
    mov x0, x20
    mov x1, x21
    bl .Lr_shift_states
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpp_ret
    ldr x12, [x19, #10304]
    add x10, x19, x20, lsl #3
    mov w11, #4
    strb w11, [x10, #0]
    strb wzr, [x10, #1]
    strb wzr, [x10, #2]
    strb wzr, [x10, #3]
    add w13, w20, #1
    cbnz w22, .Lrpp_q_lz
    strh w13, [x10, #4]
    strh w12, [x10, #6]
    b .Lrpp_ret
.Lrpp_q_lz:
    strh w12, [x10, #4]
    strh w13, [x10, #6]
    b .Lrpp_ret

// {n}, {n,}, {n,m} with optional lazy '?'
.Lrpp_brace:
    bl .Lr_parse_brace
    cmp w0, #1
    b.ne .Lrpp_ret                  // 0 = literal '{', -1 = comp_err already set
    cmp x20, x21
    b.eq .Lrpp_empty_q
    stp x1, x2, [sp, #-16]!         // save min_n, max_m
    bl .Lr_chk_lazy
    mov w22, w0
    bl .Lr_chk_second_quant
    ldp x12, x13, [sp], #16
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpp_ret
    cbnz x12, .Lrpb_min_pos
    // min_n == 0
    cmp x13, #0
    b.eq .Lrpb_zero0
    cmp x13, #-1
    b.eq .Lrpb_z_star
    // {0, m} (m >= 1): shift [x20..x21) first to make copy 0 optional, then clone m-1 optional copies from [x20+1..x21+1).
    sub x23, x13, #1
    mov x0, x20
    mov x1, x21
    bl .Lr_shift_states
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpp_ret
    ldr x14, [x19, #10304]
    add x10, x19, x20, lsl #3
    mov w11, #4
    strb w11, [x10, #0]
    strb wzr, [x10, #1]
    strb wzr, [x10, #2]
    strb wzr, [x10, #3]
    add w15, w20, #1
    cbnz w22, .Lrpb_z0_lz
    strh w15, [x10, #4]
    strh w14, [x10, #6]
    b .Lrpb_z0_nx
.Lrpb_z0_lz:
    strh w14, [x10, #4]
    strh w15, [x10, #6]
.Lrpb_z0_nx:
    add x20, x20, #1
    add x21, x21, #1
    b .Lrpb_opt_loop

.Lrpb_zero0:
    // {0}: discard atom [x20..x21)
    str x20, [x19, #10304]
    b .Lrpp_ret

.Lrpb_z_star:
    // {0,} == *
    mov x0, x20
    mov x1, x21
    bl .Lr_shift_states
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpp_ret
    mov w0, #5
    mov w1, #0
    mov w2, #0
    mov w3, w20
    mov w4, #0xFFFF
    bl .Lr_emit
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpp_ret
    ldr x14, [x19, #10304]
    add x10, x19, x20, lsl #3
    mov w11, #4
    strb w11, [x10, #0]
    strb wzr, [x10, #1]
    strb wzr, [x10, #2]
    strb wzr, [x10, #3]
    add w15, w20, #1
    cbnz w22, .Lrpb_zs_lz
    strh w15, [x10, #4]
    strh w14, [x10, #6]
    b .Lrpp_ret
.Lrpb_zs_lz:
    strh w14, [x10, #4]
    strh w15, [x10, #6]
    b .Lrpp_ret

.Lrpb_min_pos:
    // min_n >= 1: emit (min_n - 1) mandatory clones of [x20..x21)
    stp x12, x13, [sp, #-16]!
    sub x23, x12, #1
    mov x16, x20                    // last_copy_start = x20
.Lrpb_req_l:
    cbz x23, .Lrpb_req_done
    mov x0, x20
    mov x1, x21
    bl .Lr_clone_states
    mov x16, x0                     // last_copy_start
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpb_pop_ret
    sub x23, x23, #1
    b .Lrpb_req_l
.Lrpb_req_done:
    ldp x12, x13, [sp], #16
    cmp x13, #-1
    b.eq .Lrpb_unb_tail
    sub x23, x13, x12               // opt_count = max_m - min_n
.Lrpb_opt_loop:
    cbz x23, .Lrpp_ret
    mov w0, #4
    mov w1, #0
    mov w2, #0
    mov w3, #0xFFFF
    mov w4, #0xFFFF
    bl .Lr_emit
    mov x14, x0                     // split_idx
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpp_ret
    stp x14, xzr, [sp, #-16]!
    mov x0, x20
    mov x1, x21
    bl .Lr_clone_states
    ldp x14, xzr, [sp], #16
    mov x15, x0                     // body_start
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpp_ret
    ldr x16, [x19, #10304]          // skip_target
    add x10, x19, x14, lsl #3
    cbnz w22, .Lrpb_ol_lz
    strh w15, [x10, #4]
    strh w16, [x10, #6]
    b .Lrpb_ol_nx
.Lrpb_ol_lz:
    strh w16, [x10, #4]
    strh w15, [x10, #6]
.Lrpb_ol_nx:
    sub x23, x23, #1
    b .Lrpb_opt_loop

.Lrpb_unb_tail:
    // {n,} where n >= 1: append SPLIT back to last_copy_start (x16)
    ldr x14, [x19, #10304]
    add w15, w14, #1
    mov w0, #4
    mov w1, #0
    mov w2, #0
    cbnz w22, .Lrpb_ut_lz
    mov w3, w16
    mov w4, w15
    bl .Lr_emit
    b .Lrpp_ret
.Lrpb_ut_lz:
    mov w3, w15
    mov w4, w16
    bl .Lr_emit
    b .Lrpp_ret

.Lrpb_pop_ret:
    add sp, sp, #16
.Lrpp_ret:
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lr_parse_atom(): parses single regex atom (UTF-8 multi-byte chars emitted as single atom)
.Lr_parse_atom:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    ldr x8, [x19, #10344]
    ldr x9, [x19, #10352]
    cmp x8, x9
    b.hs .Lrpa_err
    ldrb w10, [x8]
    add x8, x8, #1
    str x8, [x19, #10344]

    cmp w10, #40                    // '('
    b.eq .Lrpa_grp
    cmp w10, #91                    // '['
    b.eq .Lrpa_cls
    cmp w10, #46                    // '.'
    b.eq .Lrpa_any
    cmp w10, #94                    // '^'
    b.eq .Lrpa_bol
    cmp w10, #36                    // '$'
    b.eq .Lrpa_eol
    cmp w10, #92                    // '\\'
    b.eq .Lrpa_esc
    cmp w10, #42                    // unescaped '*', '+', '?' -> error
    b.eq .Lrpa_err
    cmp w10, #43
    b.eq .Lrpa_err
    cmp w10, #63
    b.eq .Lrpa_err

    // Literal byte: if UTF-8 multi-byte lead (>= 0xC2), emit all bytes as one atom (#189)
    cmp w10, #0xC2
    b.lo .Lrpa_char
    sub x0, x8, #1                  // ptr to lead byte
    mov x1, x9                      // pat_end
    bl .Lr_decode_utf8              // w1 = ulen (0..4)
    cmp w1, #2
    b.lo .Lrpa_char
    // Emit ulen OP_CHAR states (icase=0 for non-ASCII UTF-8 bytes)
    ldr x20, [x19, #10344]
    sub x20, x20, #1                // start ptr
    mov x21, x1                     // ulen
    add x8, x20, x21
    str x8, [x19, #10344]           // advance pat_cur past full codepoint
    mov x22, #0
.Lrpa_u8l:
    cmp x22, x21
    b.hs .Lrpa_ret
    ldrb w1, [x20, x22]
    ldr x12, [x19, #10304]
    add w3, w12, #1
    mov w0, #1                      // OP_CHAR
    mov w2, #0                      // icase = 0
    mov w4, #0xFFFF
    bl .Lr_emit
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpa_ret
    add x22, x22, #1
    b .Lrpa_u8l

.Lrpa_char:
    // Emit single-byte OP_CHAR(w10, icase)
    ldr x11, [x19, #10320]
    and w2, w11, #1                 // icase
    mov w1, w10
    ldr x12, [x19, #10304]
    add w3, w12, #1
    mov w0, #1                      // OP_CHAR
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrpa_ret

.Lrpa_any:
    // Emit OP_ANY(dotall, out1=s+4, out2=s+1) + 3 OP_UCONT states for full UTF-8 codepoint matching (#189)
    ldr x11, [x19, #10320]
    ubfx w1, w11, #2, #1            // dotall
    ldr x12, [x19, #10304]
    add w3, w12, #4                 // out1 = after ucont chain
    add w4, w12, #1                 // out2 = ucont3
    mov w0, #2                      // OP_ANY
    mov w2, #0
    bl .Lr_emit
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpa_ret
    bl .Lr_emit_utf8_tail
    b .Lrpa_ret

.Lrpa_bol:
    ldr x11, [x19, #10320]
    ubfx w1, w11, #1, #1            // multiline
.Lrpa_bol_arg:
    ldr x12, [x19, #10304]
    add w3, w12, #1
    mov w0, #6                      // OP_BOL
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrpa_ret

.Lrpa_eol:
    ldr x11, [x19, #10320]
    ubfx w1, w11, #1, #1            // multiline
.Lrpa_eol_arg:
    ldr x12, [x19, #10304]
    add w3, w12, #1
    mov w0, #7                      // OP_EOL
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrpa_ret

.Lrpa_grp:
    cmp x8, x9
    b.hs .Lrpa_err
    sub x11, x9, x8
    cmp x11, #2
    b.lo .Lrpa_g_in
    ldrb w12, [x8]
    cmp w12, #63                    // '?'
    b.ne .Lrpa_g_in
    ldrb w12, [x8, #1]
    cmp w12, #58                    // ':'
    b.ne .Lrpa_g_in
    add x8, x8, #2
    str x8, [x19, #10344]
.Lrpa_g_in:
    bl .Lr_parse_expr
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpa_ret
    ldr x8, [x19, #10344]
    ldr x9, [x19, #10352]
    cmp x8, x9
    b.hs .Lrpa_err
    ldrb w10, [x8]
    cmp w10, #41                    // ')'
    b.ne .Lrpa_err
    add x8, x8, #1
    str x8, [x19, #10344]
    b .Lrpa_ret

.Lrpa_esc:
    // Unified escape decoder (#185, #187)
    bl .Lr_parse_esc
    cmp w0, #0
    b.lt .Lrpa_err
    b.eq .Lrpa_esc_byte
    cmp w0, #1
    b.eq .Lrpa_pcls
    cmp w0, #2
    b.eq .Lrpa_wb
    cmp w0, #3
    b.eq .Lrpa_nwb
    cmp w0, #4
    b.eq .Lrpa_esc_A
    // kind 5: \z (OP_EOL with multiline=0)
    mov w1, #0
    b .Lrpa_eol_arg
.Lrpa_esc_A:
    mov w1, #0
    b .Lrpa_bol_arg
.Lrpa_esc_byte:
    mov w10, w1
    b .Lrpa_char

.Lrpa_wb:
    ldr x12, [x19, #10304]
    add w3, w12, #1
    mov w0, #8
    mov w1, #0
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrpa_ret
.Lrpa_nwb:
    ldr x12, [x19, #10304]
    add w3, w12, #1
    mov w0, #9
    mov w1, #0
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrpa_ret

.Lrpa_pcls:
    // w1 = letter ('d','D','w','W','s','S')
    mov w20, w1
    sub sp, sp, #32
    stp xzr, xzr, [sp]
    stp xzr, xzr, [sp, #16]
    mov x0, sp
    mov w1, w20
    bl .Lr_fill_predef_class
    mov x0, sp
    mov w1, #0
    mov w2, #0
    bl .Lr_intern_class
    add sp, sp, #32
    cmp w0, #0
    b.lt .Lrpa_ret                  // comp_err already set
    mov w21, w0                     // class_idx
    // Uppercase (\D, \W, \S) are negated UTF-8-aware classes (arg2=3) so they consume full UTF-8 codepoints!
    cmp w20, #97
    b.lo .Lrpa_pcls_u8
    ldr x12, [x19, #10304]
    add w3, w12, #1
    mov w0, #3                      // OP_CLASS
    mov w1, w21
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrpa_ret
.Lrpa_pcls_u8:
    ldr x12, [x19, #10304]
    add w3, w12, #4
    add w4, w12, #1
    mov w0, #3                      // OP_CLASS
    mov w1, w21
    mov w2, #3                      // utf8_aware | negate_utf8
    bl .Lr_emit
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpa_ret
    bl .Lr_emit_utf8_tail
    b .Lrpa_ret

.Lrpa_cls:
    // Build 32B bitmap on stack [sp..sp+31]; x20 = u_start, x21 = negate, w22 = cp1, w23 = is_raw1
    sub sp, sp, #32
    stp xzr, xzr, [sp]
    stp xzr, xzr, [sp, #16]
    ldr x20, [x19, #10400]          // u_start = nuranges
    mov x21, #0                     // negate = 0
    ldr x8, [x19, #10344]
    ldr x9, [x19, #10352]
    cmp x8, x9
    b.hs .Lrpa_cl_err
    ldrb w10, [x8]
    cmp w10, #94                    // '^'
    b.ne .Lrpa_cl_first
    mov x21, #1
    add x8, x8, #1
    str x8, [x19, #10344]
.Lrpa_cl_first:
    // First ']' is a literal item that can start a range (e.g. []-a], #187)
    cmp x8, x9
    b.hs .Lrpa_cl_err
    ldrb w10, [x8]
    cmp w10, #93
    b.ne .Lrpa_cl_l
    add x8, x8, #1
    str x8, [x19, #10344]
    mov w22, #93
    mov w23, #0
    b .Lrpa_cl_c1

.Lrpa_cl_l:
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpa_cl_err
    ldr x8, [x19, #10344]
    ldr x9, [x19, #10352]
    cmp x8, x9
    b.hs .Lrpa_cl_err
    ldrb w10, [x8]
    add x8, x8, #1
    str x8, [x19, #10344]
    cmp w10, #93                    // ']'
    b.eq .Lrpa_cl_end
    cmp w10, #92                    // '\\'
    b.ne .Lrpa_cl_lit
    bl .Lr_parse_esc
    cmp w0, #0
    b.eq .Lrpa_cl_eb
    cmp w0, #2                      // \b -> backspace (8) inside [...] (#187)
    b.eq .Lrpa_cl_eb
    cmp w0, #1                      // predefined class \d \D \w \W \s \S
    b.ne .Lrpa_cl_err
    mov w22, w1
    mov x0, sp
    bl .Lr_fill_predef_class
    // If \D, \W, \S inside [...], also include non-ASCII codepoints 0x80..0x10FFFF
    cmp w22, #97
    b.hs .Lrpa_cl_l
    mov w0, #0x80
    movz w1, #0x0FFF
    movk w1, #0x10, lsl #16
    bl .Lr_add_urange
    b .Lrpa_cl_l
.Lrpa_cl_eb:
    mov w22, w1
    mov w23, #1                     // raw byte from escape
    b .Lrpa_cl_c1
.Lrpa_cl_lit:
    cmp w10, #0x80
    b.lo .Lrpa_cl_ascii
    sub x0, x8, #1
    mov x1, x9
    bl .Lr_decode_utf8
    cmp w1, #2
    b.lo .Lrpa_cl_rawbyte
    ldr x8, [x19, #10344]
    sub w1, w1, #1
    add x8, x8, x1
    str x8, [x19, #10344]
    mov w22, w0                     // Unicode codepoint cp1
    mov w23, #0
    b .Lrpa_cl_c1
.Lrpa_cl_rawbyte:
    mov w22, w10
    mov w23, #1
    b .Lrpa_cl_c1
.Lrpa_cl_ascii:
    mov w22, w10
    mov w23, #0

.Lrpa_cl_c1:
    // Check if followed by '-' and not ']'
    ldr x8, [x19, #10344]
    ldr x9, [x19, #10352]
    sub x11, x9, x8
    cmp x11, #2
    b.lo .Lrpa_cl_single
    ldrb w12, [x8]
    cmp w12, #45                    // '-'
    b.ne .Lrpa_cl_single
    ldrb w13, [x8, #1]
    cmp w13, #93                    // ']'
    b.eq .Lrpa_cl_single
    // Parse range end cp2 (w4 = cp2, w5 = is_raw2)
    add x8, x8, #2
    str x8, [x19, #10344]
    cmp w13, #92                    // '\\'
    b.ne .Lrpa_cl_r2lit
    bl .Lr_parse_esc
    cmp w0, #0
    b.eq .Lrpa_cl_r2eb
    cmp w0, #2                      // \b -> 8
    b.eq .Lrpa_cl_r2eb
    b .Lrpa_cl_err                  // reject \d etc. at range end (#187)
.Lrpa_cl_r2eb:
    mov w4, w1
    mov w5, #1
    b .Lrpa_cl_rng
.Lrpa_cl_r2lit:
    cmp w13, #0x80
    b.lo .Lrpa_cl_r2asc
    sub x0, x8, #1
    mov x1, x9
    bl .Lr_decode_utf8
    cmp w1, #2
    b.lo .Lrpa_cl_r2raw
    ldr x8, [x19, #10344]
    sub w1, w1, #1
    add x8, x8, x1
    str x8, [x19, #10344]
    mov w4, w0
    mov w5, #0
    b .Lrpa_cl_rng
.Lrpa_cl_r2raw:
    mov w4, w13
    mov w5, #1
    b .Lrpa_cl_rng
.Lrpa_cl_r2asc:
    mov w4, w13
    mov w5, #0

.Lrpa_cl_rng:
    cmp w22, w4
    b.hi .Lrpa_cl_err
    // If either endpoint was a raw byte escape and cp2 <= 255, set raw bitmap bits
    orr w6, w23, w5
    cbz w6, .Lrpa_cl_urng
    cmp w4, #255
    b.hi .Lrpa_cl_urng
    ldr x6, [x19, #10320]
    and w6, w6, #1                  // icase
    mov w5, w4                      // end
    mov w4, w22                     // cur
.Lrpa_cl_rbl:
    mov x0, sp
    mov w1, w4
    mov w2, w6
    bl .Lr_set_class_bit
    cmp w4, w5
    b.eq .Lrpa_cl_l
    add w4, w4, #1
    b .Lrpa_cl_rbl
.Lrpa_cl_urng:
    // Split into ASCII part (<128) and Unicode part (>=128)
    cmp w22, #128
    b.hs .Lrpa_cl_uonly
    mov w5, w4
    cmp w5, #127
    b.ls 1f
    mov w5, #127
1:  ldr x6, [x19, #10320]
    and w6, w6, #1
    mov w7, w4                      // preserve full cp2
    mov w4, w22
.Lrpa_cl_ral:
    mov x0, sp
    mov w1, w4
    mov w2, w6
    bl .Lr_set_class_bit
    cmp w4, w5
    b.eq 2f
    add w4, w4, #1
    b .Lrpa_cl_ral
2:  mov w4, w7
    cmp w4, #128
    b.lo .Lrpa_cl_l
    mov w0, #128
    mov w1, w4
    bl .Lr_add_urange
    b .Lrpa_cl_l
.Lrpa_cl_uonly:
    mov w0, w22
    mov w1, w4
    bl .Lr_add_urange
    b .Lrpa_cl_l

.Lrpa_cl_single:
    cbnz w23, .Lrpa_cl_sbmp
    cmp w22, #128
    b.hs .Lrpa_cl_su8
.Lrpa_cl_sbmp:
    ldr x14, [x19, #10320]
    and w2, w14, #1
    mov x0, sp
    mov w1, w22
    bl .Lr_set_class_bit
    b .Lrpa_cl_l
.Lrpa_cl_su8:
    mov w0, w22
    mov w1, w22
    bl .Lr_add_urange
    b .Lrpa_cl_l

.Lrpa_cl_end:
    cbz x21, .Lrpa_cl_intern
    ldp x8, x9, [sp]
    mvn x8, x8
    mvn x9, x9
    stp x8, x9, [sp]
    ldp x8, x9, [sp, #16]
    mvn x8, x8
    mvn x9, x9
    stp x8, x9, [sp, #16]
.Lrpa_cl_intern:
    ldr x8, [x19, #10400]
    sub x22, x8, x20                // u_count = nuranges - u_start
    mov x0, sp
    mov w1, w20
    mov w2, w22
    bl .Lr_intern_class
    add sp, sp, #32
    cmp w0, #0
    b.lt .Lrpa_ret
    mov w20, w0                     // ci
    // arg2 = (negate ? 3 : (u_count ? 1 : 0))
    cbnz x21, .Lrpa_cl_neg
    cbnz x22, .Lrpa_cl_posu
    ldr x12, [x19, #10304]
    add w3, w12, #1
    mov w0, #3                      // OP_CLASS (pure byte bitmap)
    mov w1, w20
    mov w2, #0
    mov w4, #0xFFFF
    bl .Lr_emit
    b .Lrpa_ret
.Lrpa_cl_neg:
    mov w2, #3                      // utf8_aware | negate_utf8
    b .Lrpa_cl_eu8
.Lrpa_cl_posu:
    mov w2, #1                      // utf8_aware
.Lrpa_cl_eu8:
    ldr x12, [x19, #10304]
    add w3, w12, #4
    add w4, w12, #1
    mov w0, #3                      // OP_CLASS
    mov w1, w20
    bl .Lr_emit
    ldr x8, [x19, #10360]
    cbnz x8, .Lrpa_ret
    bl .Lr_emit_utf8_tail
    b .Lrpa_ret

.Lrpa_cl_err:
    add sp, sp, #32
.Lrpa_err:
    mov x8, #1
    str x8, [x19, #10360]
.Lrpa_ret:
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// Multi-Tier NEON SIMD Prefilter Analyzer (.Lr_analyze_pf)
// Tiers: 1=pure_lit, 2=pure_alt_lit, 3=lit_prefix, 4=multi_first,
//        5=anchored, 6=range_first, 7=flat_seq, 8=class_first, 0=general
// ============================================================================
.Lr_analyze_pf:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!

    // 1. Check PF_PURE_LIT (1) or PF_PURE_ALT_LIT (2) using unified escape decoder (.Lr_parse_esc)
    ldr x20, [x19, #10248]          // p = pat
    ldr x8, [x19, #10288]
    add x21, x20, x8                // pend
    sub x9, x21, x20
    cmp x9, #3
    b.lo .Lra_chk_wrap
    ldrb w10, [x20]
    cmp w10, #40
    b.ne .Lra_chk_wrap
    ldrb w10, [x20, #1]
    cmp w10, #63
    b.ne .Lra_chk_wrap
    add x11, x20, #2
1:  cmp x11, x21
    b.hs .Lra_chk_wrap
    ldrb w10, [x11]
    cmp w10, #41
    b.eq 2f
    cmp w10, #105
    b.eq 3f
    cmp w10, #109
    b.eq 3f
    cmp w10, #115
    b.eq 3f
    b .Lra_chk_wrap
3:  add x11, x11, #1
    b 1b
2:  add x20, x11, #1

.Lra_chk_wrap:
    sub x9, x21, x20
    cmp x9, #3
    b.lo .Lra_pure_scan
    ldrb w10, [x20]
    cmp w10, #40
    b.ne .Lra_pure_scan
    ldrb w10, [x21, #-1]
    cmp w10, #41
    b.ne .Lra_pure_scan
    add x11, x20, #1
    ldrb w10, [x11]
    cmp w10, #63
    b.ne 4f
    ldrb w10, [x11, #1]
    cmp w10, #58
    b.ne .Lra_pure_scan
    add x11, x11, #2
4:  mov x20, x11
    sub x21, x21, #1

.Lra_pure_scan:
    cmp x20, x21
    b.hs .Lra_chk_nfa
    mov x22, #0                     // branch idx k = 0
    add x12, x19, #3712             // dst = lit_buf[0]
    mov x13, #0                     // cur_len = 0
.Lra_pl:
    cmp x20, x21
    b.hs .Lra_p_end
    ldrb w10, [x20], #1
    cmp w10, #124                   // '|'
    b.eq .Lra_p_bar
    cmp w10, #94
    b.eq .Lra_chk_nfa
    cmp w10, #36
    b.eq .Lra_chk_nfa
    cmp w10, #46
    b.eq .Lra_chk_nfa
    cmp w10, #42
    b.eq .Lra_chk_nfa
    cmp w10, #43
    b.eq .Lra_chk_nfa
    cmp w10, #63
    b.eq .Lra_chk_nfa
    cmp w10, #40
    b.eq .Lra_chk_nfa
    cmp w10, #41
    b.eq .Lra_chk_nfa
    cmp w10, #91
    b.eq .Lra_chk_nfa
    cmp w10, #93
    b.eq .Lra_chk_nfa
    cmp w10, #123
    b.eq .Lra_chk_nfa
    cmp w10, #125
    b.eq .Lra_chk_nfa
    cmp w10, #92                    // '\\' -> use unified .Lr_parse_esc (#187)
    b.ne .Lra_p_put
    str x20, [x19, #10344]
    str x21, [x19, #10352]
    stp x12, x13, [sp, #-16]!
    bl .Lr_parse_esc
    ldp x12, x13, [sp], #16
    cbnz w0, .Lra_chk_nfa           // non-byte escape (\d, \b, \A, \z, ...) -> NFA
    ldr x20, [x19, #10344]
    mov w10, w1
.Lra_p_put:
    cmp x13, #64
    b.hs .Lra_chk_nfa
    strb w10, [x12, x13]
    add x13, x13, #1
    b .Lra_pl
.Lra_p_bar:
    cbz x13, .Lra_chk_nfa
    add x14, x19, #3968
    str x13, [x14, x22, lsl #3]
    add x22, x22, #1
    cmp x22, #4
    b.hs .Lra_chk_nfa
    add x12, x19, #3712
    add x12, x12, x22, lsl #6
    mov x13, #0
    b .Lra_pl
.Lra_p_end:
    cbz x13, .Lra_chk_nfa
    add x14, x19, #3968
    str x13, [x14, x22, lsl #3]
    add x22, x22, #1
    str x22, [x19, #10336]          // pf_count = k
    cmp x22, #1
    b.ne .Lra_set_alt
    mov x8, #1                      // PF_PURE_LIT
    str x8, [x19, #10328]
    b .Lra_ret
.Lra_set_alt:
    mov x8, #2                      // PF_PURE_ALT_LIT
    str x8, [x19, #10328]
    b .Lra_ret

    // 2. Inspect compiled NFA states for Anchored / FlatSeq / LitPrefix / MultiFirst / RangeFirst / ClassFirst
.Lra_chk_nfa:
    ldrb w8, [x19, #0]
    cmp w8, #6                      // OP_BOL
    b.ne .Lra_chk_pref
    ldrb w9, [x19, #1]              // multiline
    cbnz w9, .Lra_chk_pref
    mov x8, #5                      // PF_ANCHORED
    str x8, [x19, #10328]
    b .Lra_ret

.Lra_chk_pref:
    // Tier 7: PF_FLAT_SEQ — straight-line sequence of OP_CHAR(non-icase) & OP_CLASS(byte-only) (2..32 states)
    ldr x10, [x19, #10304]          // nstates
    sub x11, x10, #1                // L = nstates - 1
    cmp x11, #2
    b.lo .Lra_chk_pref_go
    cmp x11, #32
    b.hi .Lra_chk_pref_go
    mov x12, #0
    mov x14, #-1                    // a1_off
    mov x15, #-1                    // a2_off
    mov w4, #0                      // a1_byte
    mov w5, #0                      // a2_byte
    mov x6, #0                      // has_class
.Lra_fs_l:
    cmp x12, x11
    b.hs .Lra_fs_end
    add x13, x19, x12, lsl #3
    ldrb w8, [x13, #0]
    ldrh w9, [x13, #4]
    add x7, x12, #1
    cmp w9, w7
    b.ne .Lra_chk_pref_go
    cmp w8, #1                      // OP_CHAR
    b.eq .Lra_fs_ch
    cmp w8, #3                      // OP_CLASS (byte-only)
    b.ne .Lra_chk_pref_go
    ldrb w9, [x13, #2]
    cbnz w9, .Lra_chk_pref_go
    mov x6, #1
    b .Lra_fs_nx
.Lra_fs_ch:
    ldrb w9, [x13, #2]              // icase?
    cbnz w9, .Lra_chk_pref_go
    ldrb w9, [x13, #1]
    cmp x14, #-1
    b.ne .Lra_fs_a2
    mov x14, x12
    mov w4, w9
.Lra_fs_a2:
    mov x15, x12
    mov w5, w9
.Lra_fs_nx:
    add x12, x12, #1
    b .Lra_fs_l
.Lra_fs_end:
    cbz x6, .Lra_chk_pref_go        // no OP_CLASS -> handled by PF_PURE_LIT or PF_LIT_PREFIX
    cmp x14, #-1
    b.eq .Lra_chk_pref_go
    add x17, x19, #4000             // pf_bytes
    strb w14, [x17, #0]
    strb w4, [x17, #1]
    strb w15, [x17, #2]
    strb w5, [x17, #3]
    add x14, x19, #3968
    str x11, [x14]                  // lit_lens[0] = L
    mov x8, #7                      // PF_FLAT_SEQ
    str x8, [x19, #10328]
    b .Lra_ret

.Lra_chk_pref_go:
    // Follow linear chain of OP_CHAR from state 0 (skipping leading OP_WB/OP_NWB for #374!)
    mov x10, #0                     // s = 0
    mov x14, #0                     // skip guard
.Lra_pr_skip:
    cmp x14, #8
    b.hs .Lra_chk_eps
    add x13, x19, x10, lsl #3
    ldrb w8, [x13, #0]
    cmp w8, #8                      // OP_WB
    b.eq 1f
    cmp w8, #9                      // OP_NWB
    b.ne .Lra_pr_init
1:  ldrh w10, [x13, #4]
    add x14, x14, #1
    b .Lra_pr_skip
.Lra_pr_init:
    mov x11, #0                     // len = 0
    add x12, x19, #3712             // lit_buf[0]
.Lra_pr_l:
    add x13, x19, x10, lsl #3
    ldrb w8, [x13, #0]
    cmp w8, #1                      // OP_CHAR
    b.ne .Lra_pr_done
    ldrb w9, [x13, #1]
    strb w9, [x12, x11]
    add x11, x11, #1
    cmp x11, #32
    b.hs .Lra_pr_done
    ldrh w10, [x13, #4]
    b .Lra_pr_l
.Lra_pr_done:
    cbz x11, .Lra_chk_eps
    add x14, x19, #3968
    str x11, [x14]                  // lit_lens[0] = len
    mov x8, #3                      // PF_LIT_PREFIX
    str x8, [x19, #10328]
    b .Lra_ret

.Lra_chk_eps:
    // Compute epsilon closure (SPLIT/JMP/WB/NWB) from state 0 using 256-bit bitset on stack [sp..sp+31] (#374, #190)
    sub sp, sp, #32
    stp xzr, xzr, [sp]
    stp xzr, xzr, [sp, #16]
    mov w8, #1
    strb w8, [sp, #0]               // state 0 active
.Lra_ec_l:
    mov x22, #0                     // changed = 0
    mov x8, #0
    ldr x9, [x19, #10304]
.Lra_ec_s:
    cmp x8, x9
    b.hs .Lra_ec_nx
    lsr x10, x8, #3
    and w11, w8, #7
    ldrb w12, [sp, x10]
    lsr w12, w12, w11
    tbz w12, #0, .Lra_ec_i
    add x12, x19, x8, lsl #3
    ldrb w13, [x12, #0]
    cmp w13, #5                     // OP_JMP
    b.eq .Lra_ec_jmp
    cmp w13, #8                     // OP_WB (#374)
    b.eq .Lra_ec_jmp
    cmp w13, #9                     // OP_NWB (#374)
    b.eq .Lra_ec_jmp
    cmp w13, #4                     // OP_SPLIT
    b.ne .Lra_ec_i
    ldrh w14, [x12, #6]             // out2
    lsr w15, w14, #3
    and w16, w14, #7
    mov w17, #1
    lsl w17, w17, w16
    ldrb w0, [sp, x15]
    tst w0, w17
    b.ne .Lra_ec_jmp
    orr w0, w0, w17
    strb w0, [sp, x15]
    mov x22, #1
.Lra_ec_jmp:
    ldrh w14, [x12, #4]             // out1
    lsr w15, w14, #3
    and w16, w14, #7
    mov w17, #1
    lsl w17, w17, w16
    ldrb w0, [sp, x15]
    tst w0, w17
    b.ne .Lra_ec_i
    orr w0, w0, w17
    strb w0, [sp, x15]
    mov x22, #1
.Lra_ec_i:
    add x8, x8, #1
    b .Lra_ec_s
.Lra_ec_nx:
    cbnz x22, .Lra_ec_l

    // Inspect all consuming/non-skip states in [sp..sp+31]
    mov x8, #0
    ldr x9, [x19, #10304]
    mov x10, #0                     // char_cnt (up to 4)
    mov x11, #0                     // class_cnt
    mov x16, #-1                    // class_idx
    add x17, x19, #4000             // pf_bytes
.Lra_ins:
    cmp x8, x9
    b.hs .Lra_ins_done
    lsr x12, x8, #3
    and w13, w8, #7
    ldrb w14, [sp, x12]
    lsr w14, w14, w13
    tbz w14, #0, .Lra_ins_nx
    add x12, x19, x8, lsl #3
    ldrb w13, [x12, #0]
    cmp w13, #4                     // OP_SPLIT
    b.eq .Lra_ins_nx
    cmp w13, #5                     // OP_JMP
    b.eq .Lra_ins_nx
    cmp w13, #8                     // OP_WB
    b.eq .Lra_ins_nx
    cmp w13, #9                     // OP_NWB
    b.eq .Lra_ins_nx
    cmp w13, #1                     // OP_CHAR
    b.eq .Lra_ins_ch
    cmp w13, #3                     // OP_CLASS
    b.eq .Lra_ins_cl
    b .Lra_eps_ret                  // MATCH/ANY/BOL/EOL -> PF_GENERAL (0)
.Lra_ins_ch:
    ldrb w14, [x12, #1]
    ldrb w23, [x12, #2]             // icase
    // Add byte w14 to pf_bytes (deduped, up to 4)
    mov x15, #0
3:  cmp x15, x10
    b.hs 4f
    ldrb w0, [x17, x15]
    cmp w0, w14
    b.eq .Lra_ins_ch_ic
    add x15, x15, #1
    b 3b
4:  cmp x10, #4
    b.hs .Lra_eps_ret
    strb w14, [x17, x10]
    add x10, x10, #1
.Lra_ins_ch_ic:
    // If icase and ASCII letter, also add opposite case (#374)
    cbz w23, .Lra_ins_nx
    orr w0, w14, #32
    sub w0, w0, #97
    cmp w0, #26
    b.hs .Lra_ins_nx
    eor w14, w14, #32
    mov x15, #0
5:  cmp x15, x10
    b.hs 6f
    ldrb w0, [x17, x15]
    cmp w0, w14
    b.eq .Lra_ins_nx
    add x15, x15, #1
    b 5b
6:  cmp x10, #4
    b.hs .Lra_eps_ret
    strb w14, [x17, x10]
    add x10, x10, #1
    b .Lra_ins_nx
.Lra_ins_cl:
    // Reject UTF-8-aware classes (negated or non-ASCII) for ASCII SIMD prefilters
    ldrb w14, [x12, #2]
    cbnz w14, .Lra_eps_ret
    ldrb w14, [x12, #1]
    cbz x11, 7f
    cmp x14, x16                    // same class_idx across branches -> deduplicate!
    b.eq .Lra_ins_nx
    b .Lra_eps_ret
7:  mov x16, x14
    mov x11, #1
.Lra_ins_nx:
    add x8, x8, #1
    b .Lra_ins

.Lra_ins_done:
    // Case A: only OP_CHARs (1..4 distinct bytes, 0 classes) -> PF_MULTI_FIRST (4)
    cbnz x11, .Lra_ins_rng
    cbz x10, .Lra_eps_ret
    str x10, [x19, #10336]
    mov x8, #4                      // PF_MULTI_FIRST
    str x8, [x19, #10328]
    b .Lra_eps_ret

.Lra_ins_rng:
    // Case B: 0 OP_CHARs and 1 byte-only OP_CLASS -> PF_RANGE_FIRST (6) or PF_CLASS_FIRST (8) (#374)
    cbnz x10, .Lra_eps_ret
    cmp x11, #1
    b.ne .Lra_eps_ret
    add x12, x19, #2048
    add x12, x12, x16, lsl #5
    mov w13, #-1                    // lo
    mov w14, #-1                    // hi
    mov w15, #0                     // popcnt
    mov w8, #0
.Lra_rl:
    lsr w9, w8, #3
    and w0, w8, #7
    ldrb w1, [x12, x9]
    lsr w1, w1, w0
    tbz w1, #0, .Lra_rnx
    cmp w13, #-1
    b.ne 1f
    mov w13, w8
1:  mov w14, w8
    add w15, w15, #1
.Lra_rnx:
    add w8, w8, #1
    cmp w8, #256
    b.lo .Lra_rl
    cbz w15, .Lra_eps_ret
    cmp w15, #128
    b.hi .Lra_eps_ret
    sub w0, w14, w13
    add w1, w0, #1
    cmp w1, w15
    b.ne .Lra_ins_cls8
    // Contiguous range [lo..hi] -> Tier 6 PF_RANGE_FIRST
    strb w13, [x17, #0]
    strb w0, [x17, #1]
    mov x8, #6
    str x8, [x19, #10328]
    b .Lra_eps_ret
.Lra_ins_cls8:
    // Non-contiguous ASCII class (hi < 128, e.g. \w, \s, [a-zA-Z]) -> Tier 8 PF_CLASS_FIRST (#374)
    cmp w14, #128
    b.hs .Lra_eps_ret
    strb w16, [x17, #0]             // class_idx
    mov x8, #8
    str x8, [x19, #10328]

.Lra_eps_ret:
    add sp, sp, #32
.Lra_ret:
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// Dead-State Suffix Watermark Helper (.Lr_commit_dead) (#375)
// Input: x0 = run_start[256] ptr on stack. Commits dead_from[s] = min(dead_from[s], run_start[s]).
// ============================================================================
.Lr_commit_dead:
    add x8, x19, #4096
    add x8, x8, #2048               // dead_from[256] at +6144
    ldr x9, [x19, #10320]           // flags
    tbnz x9, #5, .Lrcd_upd
    orr x9, x9, #32                 // set has_dead (bit 5)
    str x9, [x19, #10320]
    mov x10, #0x7FFFFFFFFFFFFFFF
    ldr x11, [x19, #10304]
    mov x12, #0
.Lrcd_init:
    cmp x12, x11
    b.hs .Lrcd_upd
    str x10, [x8, x12, lsl #3]
    add x12, x12, #1
    b .Lrcd_init
.Lrcd_upd:
    ldr x11, [x19, #10304]
    mov x12, #0
.Lrcd_ul:
    cmp x12, x11
    b.hs .Lrcd_ret
    ldr x13, [x0, x12, lsl #3]
    cmp x13, #0
    b.lt .Lrcd_nx
    ldr x14, [x8, x12, lsl #3]
    cmp x13, x14
    b.ge .Lrcd_nx
    str x13, [x8, x12, lsl #3]
.Lrcd_nx:
    add x12, x12, #1
    b .Lrcd_ul
.Lrcd_ret:
    ret

// ============================================================================
// Anchored Thompson NFA / Pike VM (.Lr_nfa_anchored)
// Input: x0 = start_pos, x1 = max_steps (0 = unlimited)
// Output: x0 = m_end (>= start_pos), or -1 (no match), or -2 (budget exceeded)
// ============================================================================
.Lr_nfa_anchored:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    stp x26, x27, [sp, #-16]!
    mov x24, x0                     // pos = start_pos
    mov x25, x1                     // budget (0 = unlimited)
    mov x26, #-1                    // best_end = -1
    ldr x27, [x19, #10296]          // text_len
    // Use Pike VM ordered threads if pattern has lazy quantifiers OR alternation (#119, #188)
    ldr x10, [x19, #10320]
    tst x10, #24
    b.ne .Lna_pike

    // 256-bit state sets on stack: [sp+0..31]=cur[4], [sp+32..63]=nxt[4]
    sub sp, sp, #64
    mov x8, #1
    stp x8, xzr, [sp]
    stp xzr, xzr, [sp, #16]
    mov x22, #0                     // steps = 0

.Lna_loop:
    mov x0, sp                      // cur_ptr
    mov x1, x24                     // pos
    bl .Lr_eps_closure
    // Check if OP_MATCH (state nstates-1) is active
    ldr x8, [x19, #10304]
    sub x8, x8, #1
    lsr x9, x8, #3
    and w10, w8, #7
    ldrb w11, [sp, x9]
    lsr w11, w11, w10
    tbz w11, #0, .Lna_no_m
    mov x26, x24                    // best_end = pos
.Lna_no_m:
    cmp x24, x27
    b.hs .Lna_done
    cbz x25, .Lna_step
    add x22, x22, #1
    cmp x22, x25
    b.hi .Lna_budget
.Lna_step:
    ldr x8, [x19, #10256]
    ldrb w23, [x8, x24]             // c = text[pos]
    stp xzr, xzr, [sp, #32]
    stp xzr, xzr, [sp, #48]
    add x20, sp, #32                // nxt_ptr
    mov x21, #0                     // word idx w = 0..3
.Lna_wl:
    ldr x10, [sp, x21, lsl #3]
    cbz x10, .Lna_wnx
.Lna_bl:
    rbit x11, x10
    clz x11, x11
    sub x12, x10, #1
    and x10, x10, x12
    add x11, x11, x21, lsl #6       // s = w*64 + bit
    bl .Lr_step_state               // updates [x20] for state x11 & byte w23
    cbnz x10, .Lna_bl
.Lna_wnx:
    add x21, x21, #1
    cmp x21, #4
    b.lo .Lna_wl
    // Copy nxt -> cur and check if empty
    ldp x8, x9, [sp, #32]
    stp x8, x9, [sp, #0]
    orr x12, x8, x9
    ldp x8, x9, [sp, #48]
    stp x8, x9, [sp, #16]
    orr x12, x12, x8
    orr x12, x12, x9
    cbz x12, .Lna_done
    add x24, x24, #1
    b .Lna_loop

.Lna_budget:
    add sp, sp, #64
    mov x0, #-2
    b .Lna_ret
.Lna_done:
    add sp, sp, #64
    mov x0, x26
.Lna_ret:
    ldp x26, x27, [sp], #16
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// Pike VM ordered-thread anchored matcher for lazy quantifiers & alternation (#119, #188)
// Stack frame (1088B): [0..255]=cur, [256..511]=nxt, [512..1023]=dfs, [1024..1055]=visited, [1056..1087]=nxt_seen
.Lna_pike:
    sub sp, sp, #1088
    strb wzr, [sp, #0]              // cur[0] = 0
    mov x23, #1                     // cur_len = 1
    mov x22, #0                     // steps = 0
.Lnp_pos:
    add x8, sp, #1024
    stp xzr, xzr, [x8, #0]          // visited = 0
    stp xzr, xzr, [x8, #16]
    stp xzr, xzr, [x8, #32]         // nxt_seen = 0
    stp xzr, xzr, [x8, #48]
    mov x20, #0                     // nxt_len = 0
    mov x21, #0                     // cur idx = 0
.Lnp_cur:
    cmp x21, x23
    b.hs .Lnp_after_cur
    ldrb w6, [sp, x21]
    add x21, x21, #1
    add x7, sp, #512                // dfs stack
    strb w6, [x7, #0]
    mov x6, #1                      // dfs_top = 1
.Lnp_dfs:
    cbz x6, .Lnp_cur
    sub x6, x6, #1
    ldrb w11, [x7, x6]              // state s
    // Check visited[s]
    lsr w8, w11, #3
    and w9, w11, #7
    mov w10, #1
    lsl w10, w10, w9
    add x12, sp, #1024
    ldrb w13, [x12, x8]
    tst w13, w10
    b.ne .Lnp_dfs
    orr w13, w13, w10
    strb w13, [x12, x8]
    // Dead-state watermark check (#375)
    ldr x8, [x19, #10320]
    tbz x8, #5, .Lnp_live
    add x8, x19, #4096
    add x8, x8, #2048
    ldr x9, [x8, x11, lsl #3]
    cmp x24, x9
    b.hs .Lnp_dfs
.Lnp_live:
    add x12, x19, x11, lsl #3       // sptr
    ldrb w13, [x12, #0]
    cbz w13, .Lnp_match             // OP_MATCH -> record best_end & prune lower-priority threads
    cmp w13, #4
    b.eq .Lnp_split
    cmp w13, #5
    b.eq .Lnp_jmp
    cmp w13, #6
    b.hs .Lnp_chk_anc
.Lnp_cons:
    cmp x24, x27
    b.hs .Lnp_dfs
    ldr x8, [x19, #10256]
    ldrb w0, [x8, x24]
    MATCH_CONSUMING x12, w13, w0, x24, x27, .Lnp_adv, .Lnp_dfs
.Lnp_chk_anc:
    cmp w13, #10
    b.eq .Lnp_cons
    CHECK_ANCHOR x12, w13, x24, x27, .Lnp_jmp, .Lnp_dfs
.Lnp_adv:
    // w14 = dst; deduplicate via nxt_seen[1056..1087]
    lsr w8, w14, #3
    and w9, w14, #7
    mov w10, #1
    lsl w10, w10, w9
    add x15, sp, #1056
    ldrb w16, [x15, x8]
    tst w16, w10
    b.ne .Lnp_dfs
    orr w16, w16, w10
    strb w16, [x15, x8]
    add x9, sp, #256
    strb w14, [x9, x20]
    add x20, x20, #1
    b .Lnp_dfs
.Lnp_split:
    ldrh w8, [x12, #6]              // push out2 first so out1 pops first
    strb w8, [x7, x6]
    add x6, x6, #1
.Lnp_jmp:
    ldrh w8, [x12, #4]
    strb w8, [x7, x6]
    add x6, x6, #1
    b .Lnp_dfs
.Lnp_match:
    mov x26, x24
.Lnp_after_cur:
    cbz x20, .Lnp_done
    cmp x24, x27
    b.hs .Lnp_done
    cbz x25, .Lnp_copy
    add x22, x22, #1
    cmp x22, x25
    b.hi .Lnp_bud
.Lnp_copy:
    mov x8, #0
    add x9, sp, #256
.Lnp_cpl:
    cmp x8, x20
    b.hs .Lnp_cpdone
    ldrb w10, [x9, x8]
    strb w10, [sp, x8]
    add x8, x8, #1
    b .Lnp_cpl
.Lnp_cpdone:
    mov x23, x20
    add x24, x24, #1
    b .Lnp_pos
.Lnp_bud:
    add sp, sp, #1088
    mov x0, #-2
    b .Lna_ret
.Lnp_done:
    add sp, sp, #1088
    mov x0, x26
    b .Lna_ret

// Leaf helper: .Lr_step_state(x11=s, w23=byte, x20=nxt_ptr, x24=pos, x27=text_len)
// Preserves x10, x20..x27.
.Lr_step_state:
    add x12, x19, x11, lsl #3
    ldrb w13, [x12, #0]
    MATCH_CONSUMING x12, w13, w23, x24, x27, .Lss_add, .Lss_no
.Lss_add:
    lsr w8, w14, #3
    and w9, w14, #7
    mov w15, #1
    lsl w15, w15, w9
    ldrb w16, [x20, x8]
    orr w16, w16, w15
    strb w16, [x20, x8]
.Lss_no:
    ret

// .Lr_eps_closure(x0=cur_ptr, x1=pos): closes cur[4] over SPLIT/JMP/BOL/EOL/WB/NWB (and dead_from)
.Lr_eps_closure:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    mov x22, x0                     // cur_ptr
    mov x20, x1                     // pos
    ldr x21, [x19, #10296]          // text_len
.Lec_outer:
    mov x23, #0                     // changed = 0
    mov x5, #0                      // word idx w = 0..3
.Lec_wl:
    ldr x10, [x22, x5, lsl #3]
    cbz x10, .Lec_wnx
.Lec_bl:
    rbit x11, x10
    clz x11, x11
    sub x12, x10, #1
    and x10, x10, x12
    add x11, x11, x5, lsl #6
    // Dead-state watermark check (#375)
    ldr x8, [x19, #10320]
    tbz x8, #5, .Lec_live
    add x8, x19, #4096
    add x8, x8, #2048
    ldr x9, [x8, x11, lsl #3]
    cmp x20, x9
    b.lo .Lec_live
    // Clear dead bit from cur
    lsr x8, x11, #3
    and w9, w11, #7
    mov w12, #1
    lsl w12, w12, w9
    ldrb w13, [x22, x8]
    bic w13, w13, w12
    strb w13, [x22, x8]
    b .Lec_bnx
.Lec_live:
    bl .Lec_one
.Lec_bnx:
    cbnz x10, .Lec_bl
.Lec_wnx:
    add x5, x5, #1
    cmp x5, #4
    b.lo .Lec_wl
    cbnz x23, .Lec_outer
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lec_one(x11=s, x22=cur_ptr, x20=pos, x21=text_len) -> sets x23=1 if bit added
.Lec_one:
    add x12, x19, x11, lsl #3
    ldrb w13, [x12, #0]
    cmp w13, #4
    b.eq .Leco_sp
    cmp w13, #5
    b.eq .Leco_j1
    cmp w13, #6
    b.lo .Leco_ret
    cmp w13, #10
    b.hs .Leco_ret
    CHECK_ANCHOR x12, w13, x20, x21, .Leco_j1, .Leco_ret
.Leco_sp:
    ldrh w14, [x12, #6]
    lsr w8, w14, #3
    and w9, w14, #7
    mov w15, #1
    lsl w15, w15, w9
    ldrb w16, [x22, x8]
    tst w16, w15
    b.ne .Leco_j1
    orr w16, w16, w15
    strb w16, [x22, x8]
    mov x23, #1
.Leco_j1:
    ldrh w14, [x12, #4]
    lsr w8, w14, #3
    and w9, w14, #7
    mov w15, #1
    lsl w15, w15, w9
    ldrb w16, [x22, x8]
    tst w16, w15
    b.ne .Leco_ret
    orr w16, w16, w15
    strb w16, [x22, x8]
    mov x23, #1
.Leco_ret:
    ret

// ============================================================================
// Single-Pass Thompson NFA / Pike VM (.Lr_nfa_general)
// Leftmost-first semantics: uses single-pass ordered-thread Pike VM when
// has_lazy or has_alt is set, and greedy bitset Thompson NFA otherwise (where
// leftmost-first equals leftmost-longest). Guaranteed O(N * M) per search;
// dead-state suffix watermarking also keeps multi-match loops linear (#375).
// Input: x0 = search_pos -> Output: x0 = m_start (-1 if no match), x1 = m_end
// ============================================================================
.Lr_nfa_general:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    stp x26, x27, [sp, #-16]!
    mov x24, x0                     // pos = search_pos
    mov x25, #-1                    // best_start = -1
    mov x26, #-1                    // best_end = -1
    ldr x27, [x19, #10296]          // text_len
    // If pattern has lazy quantifiers or alternation, use single-pass Pike VM (#119, #188)
    ldr x10, [x19, #10320]
    tst x10, #24
    b.ne .Lng_pike

    // Bitset Thompson NFA stack frame (2128B): [0..31]=cur, [32..63]=nxt, [64..79]=tracking, [80..2127]=run_start[256]
    sub sp, sp, #2128
    str xzr, [sp]                   // touch page
    stp xzr, xzr, [sp, #0]          // cur = 0
    stp xzr, xzr, [sp, #16]
    str xzr, [sp, #64]              // tracking = 0

.Lng_loop:
    // If best_start == -1 and bit 0 not active, inject state 0 with start = pos
    cmp x25, #-1
    b.ne .Lng_eps
    ldrb w8, [sp, #0]
    tbnz w8, #0, .Lng_eps
    orr w8, w8, #1
    strb w8, [sp, #0]
    add x8, x19, #4096              // start_cur
    str x24, [x8]

.Lng_eps:
    mov x0, sp
    mov x1, x24
    bl .Lr_eps_closure_st

    // Check OP_MATCH (state nstates - 1)
    ldr x8, [x19, #10304]
    sub x8, x8, #1
    lsr x9, x8, #3
    and w10, w8, #7
    ldrb w11, [sp, x9]
    lsr w11, w11, w10
    tbz w11, #0, .Lng_no_m
    add x10, x19, #4096
    ldr x11, [x10, x8, lsl #3]      // st = start_cur[match_state]
    cmp x25, #-1
    b.eq .Lng_take_m
    cmp x11, x25
    b.lo .Lng_take_m
    b.hi .Lng_no_m
    mov x26, x24                    // greedy: update best_end for same best_start
    str xzr, [sp, #64]              // reset dead-suffix tracking on match
    b .Lng_prune
.Lng_take_m:
    mov x25, x11
    mov x26, x24
    str xzr, [sp, #64]
.Lng_prune:
    // Prune active states whose start_cur[s] > best_start
    add x13, x19, #4096
    mov x5, #0                      // word idx 0..3
    mov x16, #0                     // any_left
.Lng_pw:
    ldr x10, [sp, x5, lsl #3]
    mov x14, #0                     // new_word
    cbz x10, .Lng_pws
.Lng_pb:
    rbit x11, x10
    clz x11, x11
    sub x8, x10, #1
    and x10, x10, x8
    add x12, x11, x5, lsl #6
    ldr x9, [x13, x12, lsl #3]
    cmp x9, x25
    b.hi .Lng_pbn
    mov x8, #1
    lsl x8, x8, x11
    orr x14, x14, x8
.Lng_pbn:
    cbnz x10, .Lng_pb
.Lng_pws:
    str x14, [sp, x5, lsl #3]
    orr x16, x16, x14
    add x5, x5, #1
    cmp x5, #4
    b.lo .Lng_pw
    cbz x16, .Lng_done
    b .Lng_chk_eof

.Lng_no_m:
    // Dead-state suffix watermark tracking (#375) when pos >= best_end + 32
    cmp x25, #-1
    b.eq .Lng_chk_eof
    ldr x8, [sp, #64]               // tracking
    cbnz x8, .Lng_trk_upd
    sub x8, x24, x26
    cmp x8, #32
    b.lo .Lng_chk_eof
    mov x8, #1
    str x8, [sp, #64]
    add x9, sp, #80                 // run_start
    ldr x10, [x19, #10304]
    mov x11, #0
    mov x12, #-1
.Lng_trk_init:
    cmp x11, x10
    b.hs .Lng_trk_upd
    str x12, [x9, x11, lsl #3]
    add x11, x11, #1
    b .Lng_trk_init
.Lng_trk_upd:
    add x9, sp, #80
    ldr x10, [x19, #10304]
    mov x11, #0
    mov x12, #-1
.Lng_trk_l:
    cmp x11, x10
    b.hs .Lng_chk_eof
    lsr x13, x11, #3
    and w14, w11, #7
    ldrb w15, [sp, x13]
    lsr w15, w15, w14
    tbz w15, #0, .Lng_trk_clr
    ldr x15, [x9, x11, lsl #3]
    cmp x15, #-1
    b.ne .Lng_trk_nx
    str x24, [x9, x11, lsl #3]
    b .Lng_trk_nx
.Lng_trk_clr:
    str x12, [x9, x11, lsl #3]
.Lng_trk_nx:
    add x11, x11, #1
    b .Lng_trk_l

.Lng_chk_eof:
    cmp x24, x27
    b.lo .Lng_step
    // Reached EOF: commit dead_from if tracking
    ldr x8, [sp, #64]
    cbz x8, .Lng_done
    add x0, sp, #80
    bl .Lr_commit_dead
    b .Lng_done

.Lng_step:
    ldr x8, [x19, #10256]
    ldrb w23, [x8, x24]
    stp xzr, xzr, [sp, #32]
    stp xzr, xzr, [sp, #48]
    add x20, sp, #32                // nxt_ptr
    mov x21, #0                     // w = 0..3
.Lng_sw:
    ldr x10, [sp, x21, lsl #3]
    cbz x10, .Lng_swnx
.Lng_sb:
    rbit x11, x10
    clz x11, x11
    sub x8, x10, #1
    and x10, x10, x8
    add x11, x11, x21, lsl #6
    bl .Lr_step_state_st
    cbnz x10, .Lng_sb
.Lng_swnx:
    add x21, x21, #1
    cmp x21, #4
    b.lo .Lng_sw

    // Swap nxt -> cur and copy active start_nxt -> start_cur
    add x13, x19, #4096             // start_cur
    add x14, x19, #8192             // start_nxt
    mov x5, #0
    mov x16, #0
.Lng_cw:
    ldr x10, [x20, x5, lsl #3]
    str x10, [sp, x5, lsl #3]
    orr x16, x16, x10
    cbz x10, .Lng_cwnx
.Lng_cb:
    rbit x11, x10
    clz x11, x11
    sub x8, x10, #1
    and x10, x10, x8
    add x12, x11, x5, lsl #6
    ldr x9, [x14, x12, lsl #3]
    str x9, [x13, x12, lsl #3]
    cbnz x10, .Lng_cb
.Lng_cwnx:
    add x5, x5, #1
    cmp x5, #4
    b.lo .Lng_cw

    cmp x25, #-1
    b.eq 5f
    cbz x16, .Lng_done
5:  add x24, x24, #1
    b .Lng_loop

.Lng_done:
    add sp, sp, #2128
    mov x0, x25
    mov x1, x26
    ldp x26, x27, [sp], #16
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// Single-Pass Ordered-Thread Pike VM (.Lng_pike) for lazy quantifiers & alternation (#119, #188, #375)
// Stack frame (3152B):
//   [0..255]=cur, [256..511]=nxt, [512..1023]=dfs, [1024..1055]=visited, [1056..1087]=nxt_seen,
//   [1088]=tracking, [1096]=cur_len, [1104..3151]=run_start[256]
.Lng_pike:
    sub sp, sp, #3152
    str xzr, [sp]                   // touch page
    str xzr, [sp, #1088]            // tracking = 0
    str xzr, [sp, #1096]            // cur_len = 0
.Lngp_pos:
    add x8, sp, #1024
    stp xzr, xzr, [x8, #0]          // visited = 0
    stp xzr, xzr, [x8, #16]
    stp xzr, xzr, [x8, #32]         // nxt_seen = 0
    stp xzr, xzr, [x8, #48]
    mov x20, #0                     // nxt_len = 0
    mov x21, #0                     // cur idx = 0
    ldr x23, [sp, #1096]            // cur_len
    mov x22, #0                     // matched_here = 0
.Lngp_cur:
    cmp x21, x23
    b.hs .Lngp_inject
    ldrb w6, [sp, x21]
    add x21, x21, #1
    add x8, x19, #4096              // start_cur
    ldr x5, [x8, x6, lsl #3]        // thread_start = start_cur[s]
    b .Lngp_run_dfs
.Lngp_inject:
    // If no match found yet (best_start == -1), inject (state=0, start=pos) at lowest priority
    cmp x25, #-1
    b.ne .Lngp_after_cur
    mov x21, #-1                    // sentinel so .Lngp_dfs returns to .Lngp_after_cur
    mov w6, #0
    mov x5, x24                     // thread_start = pos
.Lngp_run_dfs:
    add x7, sp, #512                // dfs stack
    strb w6, [x7, #0]
    mov x6, #1                      // dfs_top = 1
.Lngp_dfs:
    cbnz x6, .Lngp_pop
    cmp x21, #-1
    b.eq .Lngp_after_cur
    b .Lngp_cur
.Lngp_pop:
    sub x6, x6, #1
    ldrb w11, [x7, x6]              // state s
    // Check visited[s]
    lsr w8, w11, #3
    and w9, w11, #7
    mov w10, #1
    lsl w10, w10, w9
    add x12, sp, #1024
    ldrb w13, [x12, x8]
    tst w13, w10
    b.ne .Lngp_dfs
    orr w13, w13, w10
    strb w13, [x12, x8]
    // Dead-state watermark check (#375)
    ldr x8, [x19, #10320]
    tbz x8, #5, .Lngp_live
    add x8, x19, #4096
    add x8, x8, #2048
    ldr x9, [x8, x11, lsl #3]
    cmp x24, x9
    b.hs .Lngp_dfs
.Lngp_live:
    add x12, x19, x11, lsl #3
    ldrb w13, [x12, #0]
    cbz w13, .Lngp_match            // OP_MATCH -> record (thread_start, pos) & prune lower priority!
    cmp w13, #4
    b.eq .Lngp_split
    cmp w13, #5
    b.eq .Lngp_jmp
    cmp w13, #6
    b.hs .Lngp_chk_anc
.Lngp_cons:
    cmp x24, x27
    b.hs .Lngp_dfs
    ldr x8, [x19, #10256]
    ldrb w0, [x8, x24]
    MATCH_CONSUMING x12, w13, w0, x24, x27, .Lngp_adv, .Lngp_dfs
.Lngp_chk_anc:
    cmp w13, #10
    b.eq .Lngp_cons
    CHECK_ANCHOR x12, w13, x24, x27, .Lngp_jmp, .Lngp_dfs
.Lngp_adv:
    // w14 = dst; deduplicate via nxt_seen[1056..1087] (first/higher-priority thread wins!)
    lsr w8, w14, #3
    and w9, w14, #7
    mov w10, #1
    lsl w10, w10, w9
    add x15, sp, #1056
    ldrb w16, [x15, x8]
    tst w16, w10
    b.ne .Lngp_dfs
    orr w16, w16, w10
    strb w16, [x15, x8]
    add x9, sp, #256
    strb w14, [x9, x20]
    add x20, x20, #1
    add x9, x19, #8192              // start_nxt
    str x5, [x9, x14, lsl #3]
    b .Lngp_dfs
.Lngp_split:
    ldrh w8, [x12, #6]              // push out2 first so out1 pops first
    strb w8, [x7, x6]
    add x6, x6, #1
.Lngp_jmp:
    ldrh w8, [x12, #4]
    strb w8, [x7, x6]
    add x6, x6, #1
    b .Lngp_dfs
.Lngp_match:
    mov x25, x5                     // best_start = thread_start
    mov x26, x24                    // best_end = pos
    mov x22, #1                     // matched_here = 1
    str xzr, [sp, #1088]            // reset dead-suffix tracking on match

.Lngp_after_cur:
    // Dead-state suffix tracking (#375) when best_start != -1 and !matched_here
    cbnz x22, .Lngp_step_chk
    cmp x25, #-1
    b.eq .Lngp_step_chk
    ldr x8, [sp, #1088]
    cbnz x8, .Lngp_trk_upd
    sub x8, x24, x26
    cmp x8, #32
    b.lo .Lngp_step_chk
    mov x8, #1
    str x8, [sp, #1088]
    add x9, sp, #1104               // run_start
    ldr x10, [x19, #10304]
    mov x11, #0
    mov x12, #-1
.Lngp_trk_init:
    cmp x11, x10
    b.hs .Lngp_trk_upd
    str x12, [x9, x11, lsl #3]
    add x11, x11, #1
    b .Lngp_trk_init
.Lngp_trk_upd:
    add x9, sp, #1104
    add x16, sp, #1024              // visited
    ldr x10, [x19, #10304]
    mov x11, #0
    mov x12, #-1
.Lngp_trk_l:
    cmp x11, x10
    b.hs .Lngp_step_chk
    lsr x13, x11, #3
    and w14, w11, #7
    ldrb w15, [x16, x13]
    lsr w15, w15, w14
    tbz w15, #0, .Lngp_trk_clr
    ldr x15, [x9, x11, lsl #3]
    cmp x15, #-1
    b.ne .Lngp_trk_nx
    str x24, [x9, x11, lsl #3]
    b .Lngp_trk_nx
.Lngp_trk_clr:
    str x12, [x9, x11, lsl #3]
.Lngp_trk_nx:
    add x11, x11, #1
    b .Lngp_trk_l

.Lngp_step_chk:
    cmp x25, #-1
    b.eq 1f
    cbz x20, .Lngp_eof_chk
1:  cmp x24, x27
    b.hs .Lngp_eof_chk
    // Copy nxt -> cur and start_nxt[s] -> start_cur[s]
    mov x8, #0
    add x9, sp, #256
    add x13, x19, #4096             // start_cur
    add x14, x19, #8192             // start_nxt
.Lngp_cpl:
    cmp x8, x20
    b.hs .Lngp_cpd
    ldrb w10, [x9, x8]
    strb w10, [sp, x8]
    ldr x11, [x14, x10, lsl #3]
    str x11, [x13, x10, lsl #3]
    add x8, x8, #1
    b .Lngp_cpl
.Lngp_cpd:
    str x20, [sp, #1096]            // cur_len = nxt_len
    add x24, x24, #1
    b .Lngp_pos

.Lngp_eof_chk:
    cmp x24, x27
    b.lo .Lngp_done
    ldr x8, [sp, #1088]
    cbz x8, .Lngp_done
    add x0, sp, #1104
    bl .Lr_commit_dead
.Lngp_done:
    add sp, sp, #3152
    mov x0, x25
    mov x1, x26
    ldp x26, x27, [sp], #16
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lr_step_state_st(x11=s, w23=c, x20=nxt_ptr, x24=pos, x27=text_len): propagates min start_cur[s] into start_nxt[dst]
.Lr_step_state_st:
    add x12, x19, x11, lsl #3
    ldrb w13, [x12, #0]
    MATCH_CONSUMING x12, w13, w23, x24, x27, .Lsss_add, .Lsss_no
.Lsss_add:
    add x15, x19, #4096
    ldr x16, [x15, x11, lsl #3]     // src_start = start_cur[s]
    add x15, x19, #8192             // start_nxt
    lsr w8, w14, #3
    and w9, w14, #7
    mov w17, #1
    lsl w17, w17, w9
    ldrb w0, [x20, x8]
    tst w0, w17
    b.eq 2f
    ldr x1, [x15, x14, lsl #3]
    cmp x16, x1
    b.hs .Lsss_no
2:  orr w0, w0, w17
    strb w0, [x20, x8]
    str x16, [x15, x14, lsl #3]
.Lsss_no:
    ret

// .Lr_eps_closure_st(x0=cur_ptr, x1=pos): propagates min start_cur[s] across epsilon transitions
.Lr_eps_closure_st:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, xzr, [sp, #-16]!
    mov x24, x0                     // cur_ptr
    mov x20, x1                     // pos
    ldr x21, [x19, #10296]          // text_len
.Lecs_outer:
    mov x22, #0                     // changed = 0
    mov x5, #0
.Lecs_wl:
    ldr x10, [x24, x5, lsl #3]
    cbz x10, .Lecs_wnx
.Lecs_bl:
    rbit x11, x10
    clz x11, x11
    sub x8, x10, #1
    and x10, x10, x8
    add x11, x11, x5, lsl #6
    // Dead-state watermark check (#375)
    ldr x8, [x19, #10320]
    tbz x8, #5, .Lecs_live
    add x8, x19, #4096
    add x8, x8, #2048
    ldr x9, [x8, x11, lsl #3]
    cmp x20, x9
    b.lo .Lecs_live
    lsr x8, x11, #3
    and w9, w11, #7
    mov w12, #1
    lsl w12, w12, w9
    ldrb w13, [x24, x8]
    bic w13, w13, w12
    strb w13, [x24, x8]
    b .Lecs_bnx
.Lecs_live:
    bl .Lecs_one
.Lecs_bnx:
    cbnz x10, .Lecs_bl
.Lecs_wnx:
    add x5, x5, #1
    cmp x5, #4
    b.lo .Lecs_wl
    cbnz x22, .Lecs_outer
    ldp x24, xzr, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lecs_add(w14=dst, x23=src_start, x24=cur_ptr) -> sets x22=1 if changed
.Lecs_add:
    add x15, x19, #4096
    lsr w8, w14, #3
    and w9, w14, #7
    mov w17, #1
    lsl w17, w17, w9
    ldrb w0, [x24, x8]
    tst w0, w17
    b.eq 2f
    ldr x1, [x15, x14, lsl #3]
    cmp x23, x1
    b.hs 9f
2:  orr w0, w0, w17
    strb w0, [x24, x8]
    str x23, [x15, x14, lsl #3]
    mov x22, #1
9:  ret

.Lecs_one:
    add x12, x19, x11, lsl #3
    ldrb w13, [x12, #0]
    cmp w13, #4
    b.lo .Lecso_ret
    cmp w13, #10
    b.hs .Lecso_ret
    add x15, x19, #4096
    ldr x23, [x15, x11, lsl #3]
    cmp w13, #4
    b.eq .Lecso_sp
    cmp w13, #5
    b.eq .Lecso_j1
    CHECK_ANCHOR x12, w13, x20, x21, .Lecso_j1, .Lecso_ret
.Lecso_sp:
    stp x29, x30, [sp, #-16]!
    ldrh w14, [x12, #6]
    bl .Lecs_add
    ldrh w14, [x12, #4]
    bl .Lecs_add
    ldp x29, x30, [sp], #16
    ret
.Lecso_j1:
    ldrh w14, [x12, #4]
    b .Lecs_add
.Lecso_ret:
    ret

// ============================================================================
// Multi-Tier NEON SIMD Match Finder (.Lr_find_next)
// Input: x0 = search_pos -> Output: x0 = m_start (-1 if no match), x1 = m_end
// ============================================================================
// Helper: .Lr_lit_eq(x0=text_ptr, x1=lit_ptr, x2=len, x3=icase) -> w0=0|1
.Lr_lit_eq:
    mov x8, #0
    cbnz x3, .Lle_ic
.Lle_cs:
    sub x9, x2, x8
    cmp x9, #8
    b.lo .Lle_cs1
    ldr x10, [x0, x8]
    ldr x11, [x1, x8]
    cmp x10, x11
    b.ne .Lle_no
    add x8, x8, #8
    b .Lle_cs
.Lle_cs1:
    cmp x8, x2
    b.hs .Lle_yes
    ldrb w10, [x0, x8]
    ldrb w11, [x1, x8]
    cmp w10, w11
    b.ne .Lle_no
    add x8, x8, #1
    b .Lle_cs1
.Lle_ic:
    cmp x8, x2
    b.hs .Lle_yes
    ldrb w10, [x0, x8]
    ldrb w11, [x1, x8]
    cmp w10, w11
    b.eq .Lle_ic_nx
    orr w12, w11, #32
    sub w12, w12, #97
    cmp w12, #26
    b.hs .Lle_no
    eor w11, w11, #32
    cmp w10, w11
    b.ne .Lle_no
.Lle_ic_nx:
    add x8, x8, #1
    b .Lle_ic
.Lle_yes:
    mov w0, #1
    ret
.Lle_no:
    mov w0, #0
    ret

.Lr_find_next:
    ldr x8, [x19, #10328]           // pf_mode
    cmp x8, #1
    b.eq .Lfn_pure_lit
    cmp x8, #2
    b.eq .Lfn_pure_alt
    cmp x8, #3
    b.eq .Lfn_lit_pref
    cmp x8, #4
    b.eq .Lfn_multi
    cmp x8, #5
    b.eq .Lfn_anchored
    cmp x8, #6
    b.eq .Lfn_range
    cmp x8, #7
    b.eq .Lfn_flat_seq
    cmp x8, #8
    b.eq .Lfn_class
    b .Lr_nfa_general

// --- Tier 5: Anchored ^... / \A... ---
.Lfn_anchored:
    cbnz x0, .Lfn_none
    stp x29, x30, [sp, #-16]!
    mov x0, #0
    mov x1, #0
    bl .Lr_nfa_anchored
    ldp x29, x30, [sp], #16
    cmp x0, #-1
    b.eq .Lfn_none
    mov x1, x0
    mov x0, #0
    ret

// --- Tier 1 & Tier 3: 16B NEON 1-byte / 2-byte (first+last) Literal Scan ---
.Lfn_pure_lit:
.Lfn_lit_pref:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    stp x26, x27, [sp, #-16]!
    mov x20, x0                     // pos
    ldr x21, [x19, #10256]          // text
    ldr x22, [x19, #10296]          // text_len
    add x23, x19, #3712             // lit0
    ldr x24, [x19, #3968]           // lit_len
    ldr x25, [x19, #10320]
    and x25, x25, #1                // icase
    ldr x26, [x19, #10328]          // mode (1 or 3)

    cmp x24, x22
    b.hi .Lfl_none
    sub x27, x22, x24               // max_start = text_len - lit_len
    cmp x20, x27
    b.hi .Lfl_none

    ldrb w8, [x23, #0]
    mov w4, #0
    cbz x25, 1f
    orr w9, w8, #32
    sub w9, w9, #97
    cmp w9, #26
    b.hs 1f
    orr w8, w8, #32
    mov w4, #1
1:  dup v16.16b, w8
    mov w9, #0x20
    dup v19.16b, w9
    sub x14, x24, #1                // last_off
    ldrb w8, [x23, x14]
    mov w5, #0
    cbz x25, 2f
    orr w9, w8, #32
    sub w9, w9, #97
    cmp w9, #26
    b.hs 2f
    orr w8, w8, #32
    mov w5, #1
2:  dup v17.16b, w8

.Lfl_vloop:
    add x8, x20, #15
    cmp x8, x27
    b.hi .Lfl_tail
    add x9, x21, x20
    ldr q0, [x9]
    cbz w4, 3f
    orr v0.16b, v0.16b, v19.16b
3:  cmeq v2.16b, v0.16b, v16.16b
    cbz x14, .Lfl_vchk
    add x10, x9, x14
    ldr q1, [x10]
    cbz w5, 4f
    orr v1.16b, v1.16b, v19.16b
4:  cmeq v3.16b, v1.16b, v17.16b
    and v2.16b, v2.16b, v3.16b
.Lfl_vchk:
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lfl_vhit
    add x20, x20, #16
    b .Lfl_vloop

.Lfl_vhit:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x16, x20, x13
    cmp x24, #2
    b.hi .Lfl_vcmp
    cbnz x25, .Lfl_vcmp
    b .Lfl_vok
.Lfl_vcmp:
    stp x4, x5, [sp, #-16]!
    stp x11, x14, [sp, #-16]!
    stp x16, xzr, [sp, #-16]!
    add x0, x21, x16
    mov x1, x23
    mov x2, x24
    mov x3, x25
    bl .Lr_lit_eq
    ldp x16, xzr, [sp], #16
    ldp x11, x14, [sp], #16
    ldp x4, x5, [sp], #16
    cbz w0, .Lfl_vnx
.Lfl_vok:
    cmp x26, #1
    b.eq .Lfl_pure_hit
    stp x4, x5, [sp, #-16]!
    stp x11, x14, [sp, #-16]!
    stp x16, xzr, [sp, #-16]!
    mov x0, x16
    mov x1, #256
    bl .Lr_nfa_anchored
    ldp x16, xzr, [sp], #16
    ldp x11, x14, [sp], #16
    ldp x4, x5, [sp], #16
    cmp x0, #-2
    b.eq .Lfl_fallback
    cmp x0, #-1
    b.ne .Lfl_nfa_hit
.Lfl_vnx:
    cbnz x11, .Lfl_vhit
    add x20, x20, #16
    b .Lfl_vloop

.Lfl_tail:
    cmp x20, x27
    b.hi .Lfl_none
    add x0, x21, x20
    mov x1, x23
    mov x2, x24
    mov x3, x25
    bl .Lr_lit_eq
    cbz w0, .Lfl_tnx
    mov x16, x20
    cmp x26, #1
    b.eq .Lfl_pure_hit
    mov x0, x16
    mov x1, #256
    bl .Lr_nfa_anchored
    mov x16, x20
    cmp x0, #-2
    b.eq .Lfl_fallback
    cmp x0, #-1
    b.ne .Lfl_nfa_hit
.Lfl_tnx:
    add x20, x20, #1
    b .Lfl_tail

.Lfl_pure_hit:
    mov x0, x16
    add x1, x16, x24
    b .Lfl_ret
.Lfl_nfa_hit:
    mov x1, x0
    mov x0, x16
    b .Lfl_ret
.Lfl_fallback:
    mov x0, x16
    bl .Lr_nfa_general
    b .Lfl_ret
.Lfl_none:
    mov x0, #-1
    mov x1, #-1
.Lfl_ret:
    ldp x26, x27, [sp], #16
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// --- Tier 2: PF_PURE_ALT_LIT (16B NEON Parallel Multi-Literal Scan, leftmost-first) ---
.Lfn_pure_alt:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    stp x26, x27, [sp, #-16]!
    mov x20, x0
    ldr x21, [x19, #10256]
    ldr x22, [x19, #10296]
    ldr x23, [x19, #10336]          // k (2..4)
    ldr x25, [x19, #10320]
    and x25, x25, #1                // icase
    mov w26, #0
    mov w9, #0x20
    dup v20.16b, w9
    ldrb w8, [x19, #3712]
    cbz x25, 1f
    orr w9, w8, #32
    sub w9, w9, #97
    cmp w9, #26
    b.hs 1f
    orr w8, w8, #32
    orr w26, w26, #1
1:  dup v16.16b, w8
    add x10, x19, #3776             // 3712 + 64
    ldrb w8, [x10]
    cbz x25, 2f
    orr w9, w8, #32
    sub w9, w9, #97
    cmp w9, #26
    b.hs 2f
    orr w8, w8, #32
    orr w26, w26, #2
2:  dup v17.16b, w8
    cmp x23, #3
    b.lo .Lfa_vloop
    add x10, x19, #3840             // 3712 + 128
    ldrb w8, [x10]
    cbz x25, 3f
    orr w9, w8, #32
    sub w9, w9, #97
    cmp w9, #26
    b.hs 3f
    orr w8, w8, #32
    orr w26, w26, #4
3:  dup v18.16b, w8
    cmp x23, #4
    b.lo .Lfa_vloop
    add x10, x19, #3904             // 3712 + 192
    ldrb w8, [x10]
    cbz x25, 4f
    orr w9, w8, #32
    sub w9, w9, #97
    cmp w9, #26
    b.hs 4f
    orr w8, w8, #32
    orr w26, w26, #8
4:  dup v19.16b, w8

.Lfa_vloop:
    add x8, x20, #16
    cmp x8, x22
    b.hi .Lfa_tail
    ldr q0, [x21, x20]
    orr v1.16b, v0.16b, v20.16b
    tst w26, #1
    b.ne 1f
    cmeq v2.16b, v0.16b, v16.16b
    b 2f
1:  cmeq v2.16b, v1.16b, v16.16b
2:  tst w26, #2
    b.ne 3f
    cmeq v3.16b, v0.16b, v17.16b
    b 4f
3:  cmeq v3.16b, v1.16b, v17.16b
4:  orr v2.16b, v2.16b, v3.16b
    cmp x23, #3
    b.lo 7f
    tst w26, #4
    b.ne 5f
    cmeq v3.16b, v0.16b, v18.16b
    b 6f
5:  cmeq v3.16b, v1.16b, v18.16b
6:  orr v2.16b, v2.16b, v3.16b
    cmp x23, #4
    b.lo 7f
    tst w26, #8
    b.ne 8f
    cmeq v3.16b, v0.16b, v19.16b
    b 9f
8:  cmeq v3.16b, v1.16b, v19.16b
9:  orr v2.16b, v2.16b, v3.16b
7:  shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lfa_vhit
    add x20, x20, #16
    b .Lfa_vloop

.Lfa_vhit:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x24, x20, x13
    mov x27, #0
.Lfa_bl:
    cmp x27, x23
    b.hs .Lfa_vnx
    add x10, x19, #3968
    ldr x14, [x10, x27, lsl #3]
    add x15, x24, x14
    cmp x15, x22
    b.hi .Lfa_bnx
    add x1, x19, #3712
    add x1, x1, x27, lsl #6
    add x0, x21, x24
    mov x2, x14
    mov x3, x25
    stp x11, x14, [sp, #-16]!
    bl .Lr_lit_eq
    ldp x11, x14, [sp], #16
    cbnz w0, .Lfa_hit
.Lfa_bnx:
    add x27, x27, #1
    b .Lfa_bl
.Lfa_vnx:
    cbnz x11, .Lfa_vhit
    add x20, x20, #16
    b .Lfa_vloop

.Lfa_tail:
    cmp x20, x22
    b.hs .Lfa_none
    mov x24, x20
    mov x27, #0
.Lfa_tl:
    cmp x27, x23
    b.hs .Lfa_tnx
    add x10, x19, #3968
    ldr x14, [x10, x27, lsl #3]
    add x15, x24, x14
    cmp x15, x22
    b.hi .Lfa_tbnx
    add x1, x19, #3712
    add x1, x1, x27, lsl #6
    add x0, x21, x24
    mov x2, x14
    mov x3, x25
    stp x14, xzr, [sp, #-16]!
    bl .Lr_lit_eq
    ldp x14, xzr, [sp], #16
    cbnz w0, .Lfa_hit
.Lfa_tbnx:
    add x27, x27, #1
    b .Lfa_tl
.Lfa_tnx:
    add x20, x20, #1
    b .Lfa_tail

.Lfa_hit:
    mov x0, x24
    add x1, x24, x14
    b .Lfa_ret
.Lfa_none:
    mov x0, #-1
    mov x1, #-1
.Lfa_ret:
    ldp x26, x27, [sp], #16
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// --- Tier 4: PF_MULTI_FIRST (16B NEON 1..4 first-byte OR -> Anchored NFA) ---
.Lfn_multi:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    mov x20, x0
    ldr x21, [x19, #10256]
    ldr x22, [x19, #10296]
    ldr x23, [x19, #10336]          // k = 1..4
    add x10, x19, #4000
    ldrb w8, [x10, #0]
    dup v16.16b, w8
    ldrb w8, [x10, #1]
    dup v17.16b, w8
    ldrb w8, [x10, #2]
    dup v18.16b, w8
    ldrb w8, [x10, #3]
    dup v19.16b, w8
.Lfm_vl:
    add x8, x20, #16
    cmp x8, x22
    b.hi .Lfm_tail
    ldr q0, [x21, x20]
    cmeq v2.16b, v0.16b, v16.16b
    cmp x23, #2
    b.lo 1f
    cmeq v3.16b, v0.16b, v17.16b
    orr v2.16b, v2.16b, v3.16b
    cmp x23, #3
    b.lo 1f
    cmeq v3.16b, v0.16b, v18.16b
    orr v2.16b, v2.16b, v3.16b
    cmp x23, #4
    b.lo 1f
    cmeq v3.16b, v0.16b, v19.16b
    orr v2.16b, v2.16b, v3.16b
1:  shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lfm_hit
    add x20, x20, #16
    b .Lfm_vl
.Lfm_hit:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x24, x20, x13
    stp x11, xzr, [sp, #-16]!
    mov x0, x24
    mov x1, #256
    bl .Lr_nfa_anchored
    ldp x11, xzr, [sp], #16
    cmp x0, #-2
    b.eq .Lfm_fb
    cmp x0, #-1
    b.ne .Lfm_ok
    cbnz x11, .Lfm_hit
    add x20, x20, #16
    b .Lfm_vl
.Lfm_tail:
    cmp x20, x22
    b.hs .Lfm_no
    ldrb w8, [x21, x20]
    add x10, x19, #4000
    mov x11, #0
2:  cmp x11, x23
    b.hs .Lfm_tnx
    ldrb w9, [x10, x11]
    cmp w8, w9
    b.eq 3f
    add x11, x11, #1
    b 2b
3:  mov x24, x20
    mov x0, x24
    mov x1, #256
    bl .Lr_nfa_anchored
    cmp x0, #-2
    b.eq .Lfm_fb
    cmp x0, #-1
    b.ne .Lfm_ok
.Lfm_tnx:
    add x20, x20, #1
    b .Lfm_tail
.Lfm_ok:
    mov x1, x0
    mov x0, x24
    b .Lfm_ret
.Lfm_fb:
    mov x0, x24
    bl .Lr_nfa_general
    b .Lfm_ret
.Lfm_no:
    mov x0, #-1
    mov x1, #-1
.Lfm_ret:
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// --- Tier 6: PF_RANGE_FIRST (16B NEON unsigned range (c - lo) <= span -> Anchored NFA) ---
.Lfn_range:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    mov x20, x0
    ldr x21, [x19, #10256]
    ldr x22, [x19, #10296]
    add x10, x19, #4000
    ldrb w23, [x10, #0]             // lo
    ldrb w25, [x10, #1]             // span
    dup v16.16b, w23
    dup v17.16b, w25
.Lfr_vl:
    add x8, x20, #16
    cmp x8, x22
    b.hi .Lfr_tail
    ldr q0, [x21, x20]
    sub v1.16b, v0.16b, v16.16b
    cmhs v2.16b, v17.16b, v1.16b
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lfr_hit
    add x20, x20, #16
    b .Lfr_vl
.Lfr_hit:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x24, x20, x13
    stp x11, xzr, [sp, #-16]!
    mov x0, x24
    mov x1, #256
    bl .Lr_nfa_anchored
    ldp x11, xzr, [sp], #16
    cmp x0, #-2
    b.eq .Lfr_fb
    cmp x0, #-1
    b.ne .Lfr_ok
    cbnz x11, .Lfr_hit
    add x20, x20, #16
    b .Lfr_vl
.Lfr_tail:
    cmp x20, x22
    b.hs .Lfr_no
    ldrb w8, [x21, x20]
    sub w8, w8, w23
    and w8, w8, #255
    cmp w8, w25
    b.hi .Lfr_tnx
    mov x24, x20
    mov x0, x24
    mov x1, #256
    bl .Lr_nfa_anchored
    cmp x0, #-2
    b.eq .Lfr_fb
    cmp x0, #-1
    b.ne .Lfr_ok
.Lfr_tnx:
    add x20, x20, #1
    b .Lfr_tail
.Lfr_ok:
    mov x1, x0
    mov x0, x24
    b .Lfr_ret
.Lfr_fb:
    mov x0, x24
    bl .Lr_nfa_general
    b .Lfr_ret
.Lfr_no:
    mov x0, #-1
    mov x1, #-1
.Lfr_ret:
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// --- Tier 8: PF_CLASS_FIRST (16B NEON tbl 128-bit ASCII bitmap scan -> Anchored NFA, #374) ---
.Lfn_class:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    mov x20, x0
    ldr x21, [x19, #10256]
    ldr x22, [x19, #10296]
    add x10, x19, #4000
    ldrb w8, [x10, #0]              // class_idx
    add x23, x19, #2048
    add x23, x23, x8, lsl #5        // class_ptr
    ldr q16, [x23]                  // 128-bit ASCII bitmap (bytes 0..15)
    movz x8, #0x0201
    movk x8, #0x0804, lsl #16
    movk x8, #0x2010, lsl #32
    movk x8, #0x8040, lsl #48
    movi v17.16b, #0
    mov v17.d[0], x8                // {1,2,4,8,16,32,64,128, 0..0}
    mov w8, #7
    dup v18.16b, w8                 // 0x07
.Lfc_vl:
    add x8, x20, #16
    cmp x8, x22
    b.hi .Lfc_tail
    ldr q0, [x21, x20]
    and v1.16b, v0.16b, v18.16b
    ushr v2.16b, v0.16b, #3         // >= 16 for non-ASCII -> tbl returns 0
    tbl v1.16b, {v17.16b}, v1.16b
    tbl v2.16b, {v16.16b}, v2.16b
    cmtst v2.16b, v2.16b, v1.16b
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lfc_hit
    add x20, x20, #16
    b .Lfc_vl
.Lfc_hit:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x24, x20, x13
    stp x11, xzr, [sp, #-16]!
    mov x0, x24
    mov x1, #256
    bl .Lr_nfa_anchored
    ldp x11, xzr, [sp], #16
    cmp x0, #-2
    b.eq .Lfc_fb
    cmp x0, #-1
    b.ne .Lfc_ok
    cbnz x11, .Lfc_hit
    add x20, x20, #16
    b .Lfc_vl
.Lfc_tail:
    cmp x20, x22
    b.hs .Lfc_no
    ldrb w8, [x21, x20]
    cmp w8, #128
    b.hs .Lfc_tnx
    lsr w9, w8, #3
    and w10, w8, #7
    ldrb w11, [x23, x9]
    lsr w11, w11, w10
    tbz w11, #0, .Lfc_tnx
    mov x24, x20
    mov x0, x24
    mov x1, #256
    bl .Lr_nfa_anchored
    cmp x0, #-2
    b.eq .Lfc_fb
    cmp x0, #-1
    b.ne .Lfc_ok
.Lfc_tnx:
    add x20, x20, #1
    b .Lfc_tail
.Lfc_ok:
    mov x1, x0
    mov x0, x24
    b .Lfc_ret
.Lfc_fb:
    mov x0, x24
    bl .Lr_nfa_general
    b .Lfc_ret
.Lfc_no:
    mov x0, #-1
    mov x1, #-1
.Lfc_ret:
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.Lfn_none:
    mov x0, #-1
    mov x1, #-1
    ret

// --- Tier 7: PF_FLAT_SEQ (16B NEON 1/2 internal literal anchors -> inline flat sequence check) ---
.Lfn_flat_seq:
    stp x29, x30, [sp, #-16]!
    stp x20, x21, [sp, #-16]!
    stp x22, x23, [sp, #-16]!
    stp x24, x25, [sp, #-16]!
    stp x26, x27, [sp, #-16]!
    mov x20, x0
    ldr x21, [x19, #10256]
    ldr x22, [x19, #10296]
    ldr x23, [x19, #3968]           // L = seq_len
    cmp x23, x22
    b.hi .Lfsq_no
    sub x27, x22, x23
    cmp x20, x27
    b.hi .Lfsq_no
    add x10, x19, #4000
    ldrb w24, [x10, #0]
    ldrb w8, [x10, #1]
    dup v16.16b, w8
    ldrb w25, [x10, #2]
    ldrb w8, [x10, #3]
    dup v17.16b, w8
.Lfsq_vl:
    add x8, x20, #15
    cmp x8, x27
    b.hi .Lfsq_tl
    add x9, x21, x20
    ldr q0, [x9, x24]
    cmeq v2.16b, v0.16b, v16.16b
    cmp x24, x25
    b.eq .Lfsq_vc
    ldr q1, [x9, x25]
    cmeq v3.16b, v1.16b, v17.16b
    and v2.16b, v2.16b, v3.16b
.Lfsq_vc:
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lfsq_vh
    add x20, x20, #16
    b .Lfsq_vl
.Lfsq_vh:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x26, x20, x13
    add x9, x21, x26
    mov x8, #0
.Lfsq_ck:
    cmp x8, x23
    b.hs .Lfsq_hit
    ldrb w0, [x9, x8]
    add x10, x19, x8, lsl #3
    ldrb w1, [x10, #0]
    cmp w1, #1
    b.eq .Lfsq_ch
    FLATSEQ_CLASS_TEST .Lfsq_vnx
    add x8, x8, #1
    b .Lfsq_ck
.Lfsq_ch:
    ldrb w2, [x10, #1]
    cmp w0, w2
    b.ne .Lfsq_vnx
    add x8, x8, #1
    b .Lfsq_ck
.Lfsq_vnx:
    cbnz x11, .Lfsq_vh
    add x20, x20, #16
    b .Lfsq_vl
.Lfsq_tl:
    cmp x20, x27
    b.hi .Lfsq_no
    add x9, x21, x20
    mov x8, #0
.Lfsq_tck:
    cmp x8, x23
    b.hs .Lfsq_thit
    ldrb w0, [x9, x8]
    add x10, x19, x8, lsl #3
    ldrb w1, [x10, #0]
    cmp w1, #1
    b.eq .Lfsq_tch
    FLATSEQ_CLASS_TEST .Lfsq_tnx
    add x8, x8, #1
    b .Lfsq_tck
.Lfsq_tch:
    ldrb w2, [x10, #1]
    cmp w0, w2
    b.ne .Lfsq_tnx
    add x8, x8, #1
    b .Lfsq_tck
.Lfsq_tnx:
    add x20, x20, #1
    b .Lfsq_tl
.Lfsq_thit:
    mov x26, x20
.Lfsq_hit:
    mov x0, x26
    add x1, x26, x23
    b .Lfsq_ret
.Lfsq_no:
    mov x0, #-1
    mov x1, #-1
.Lfsq_ret:
    ldp x26, x27, [sp], #16
    ldp x24, x25, [sp], #16
    ldp x22, x23, [sp], #16
    ldp x20, x21, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// Operations 0..7
// ============================================================================

// op 0: test(pat, text) -> bool
.Lr_op_test:
    mov x0, #0
    bl .Lr_find_next
    cmp x0, #-1
    cset x0, ne
    b .Lr_exit

// op 1: find(pat, text, out_opt) -> out_opt (str?)
.Lr_op_find:
    mov x0, #0
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lr_ret_arg3
    mov x20, x0
    sub x21, x1, x0
    add x0, x21, #1
    ldr x8, [x19, #10272]
    blr x8
    mov x22, x0
    ldr x1, [x19, #10256]
    add x1, x1, x20
    mov x2, x21
    bl .Lr_memcpy
    strb wzr, [x22, x21]
    ldr x9, [x19, #10264]
    mov x8, #1
    stp x8, x22, [x9]
    mov x0, x9
    b .Lr_exit

// op 2: findIndex(pat, text, out_opt) -> out_opt (i64?)
.Lr_op_find_idx:
    mov x0, #0
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lr_ret_arg3
    ldr x9, [x19, #10264]
    mov x8, #1
    stp x8, x0, [x9]
    mov x0, x9
    b .Lr_exit

// op 3: count(pat, text) -> i64
// Ultra-hot NEON fast paths for modes 1, 2, 3 (<lit><class>+), and 7 (flat_seq).
.Lr_op_count:
    ldr x8, [x19, #10328]
    cmp x8, #1
    b.eq .Lrc_fast_lit
    cmp x8, #2
    b.eq .Lrc_fast_alt
    cmp x8, #3
    b.eq .Lrc_fast_pref
    cmp x8, #7
    b.eq .Lrc_fast_flatseq
.Lrc_gen_entry:
    mov x20, #0                     // count
    mov x21, #0                     // pos
    ldr x22, [x19, #10296]          // text_len
.Lrc_gl:
    mov x0, x21
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lrc_gdone
    add x20, x20, #1
    cmp x1, x0
    b.hi .Lrc_gadv
    // Zero-length match: advance past one UTF-8 codepoint (#189)
    cmp x0, x22
    b.hs .Lrc_gdone
    bl .Lr_utf8_next
    mov x21, x0
    b .Lrc_gl
.Lrc_gadv:
    mov x21, x1
    b .Lrc_gl
.Lrc_gdone:
    mov x0, x20
    b .Lr_exit

// Ultra-hot NEON count loop for PF_PURE_LIT (case-sensitive 1B or 2B filter pinned in v16/v17)
.Lrc_fast_lit:
    ldr x25, [x19, #10320]
    tbnz x25, #0, .Lrc_gen_entry
    ldr x21, [x19, #10256]
    ldr x22, [x19, #10296]
    add x23, x19, #3712
    ldr x24, [x19, #3968]
    cmp x24, x22
    b.hi .Lr_ret0
    sub x27, x22, x24
    sub x14, x24, #1
    ldrb w8, [x23, #0]
    dup v16.16b, w8
    ldrb w8, [x23, x14]
    dup v17.16b, w8
    mov x20, #0
    mov x26, #0
.Lrc_fl_vl:
    add x8, x20, #15
    cmp x8, x27
    b.hi .Lrc_fl_tl
    add x9, x21, x20
    ldr q0, [x9]
    cmeq v2.16b, v0.16b, v16.16b
    cbz x14, .Lrc_fl_chk
    ldr q1, [x9, x14]
    cmeq v3.16b, v1.16b, v17.16b
    and v2.16b, v2.16b, v3.16b
.Lrc_fl_chk:
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lrc_fl_hit
    add x20, x20, #16
    b .Lrc_fl_vl
.Lrc_fl_hit:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x16, x20, x13
    cmp x24, #2
    b.ls .Lrc_fl_m
    mov x8, #1
    add x9, x21, x16
1:  cmp x8, x14
    b.hs .Lrc_fl_m
    ldrb w0, [x9, x8]
    ldrb w1, [x23, x8]
    cmp w0, w1
    b.ne .Lrc_fl_nx
    add x8, x8, #1
    b 1b
.Lrc_fl_m:
    add x26, x26, #1
    add x20, x16, x24
    b .Lrc_fl_vl
.Lrc_fl_nx:
    cbnz x11, .Lrc_fl_hit
    add x20, x20, #16
    b .Lrc_fl_vl
.Lrc_fl_tl:
    cmp x20, x27
    b.hi .Lrc_fl_done
    add x0, x21, x20
    mov x1, x23
    mov x2, x24
    mov x3, #0
    bl .Lr_lit_eq
    cbz w0, 2f
    add x26, x26, #1
    add x20, x20, x24
    b .Lrc_fl_tl
2:  add x20, x20, #1
    b .Lrc_fl_tl
.Lrc_fl_done:
    mov x0, x26
    b .Lr_exit

// Ultra-hot NEON 2-byte SIMD Teddy (tbl) + 32-bit addp bitmask count loop for PF_PURE_ALT_LIT.
// Works for k = 2..4 literals (len >= 2) with 1 fmov per 32 bytes, checking branches in order.
.Lrc_fast_alt:
    ldr x25, [x19, #10320]
    tbnz x25, #0, .Lrc_gen_entry
    ldr x21, [x19, #10256]
    ldr x22, [x19, #10296]
    ldr x23, [x19, #10336]          // k (2..4)
    cmp x23, #2
    b.lo .Lrc_fa_1byte
    cmp x23, #4
    b.hi .Lrc_fa_1byte
    add x10, x19, #3968
    mov x8, #0
.Lrc_ft_cl:
    cmp x8, x23
    b.hs .Lrc_ft_build
    ldr x9, [x10, x8, lsl #3]
    cmp x9, #2
    b.lo .Lrc_fa_1byte
    add x8, x8, #1
    b .Lrc_ft_cl
.Lrc_ft_build:
    sub sp, sp, #64
    movi v0.16b, #0
    stp q0, q0, [sp]
    stp q0, q0, [sp, #32]
    mov x8, #0
.Lrc_ft_bl:
    cmp x8, x23
    b.hs .Lrc_ft_load
    mov w9, #1
    lsl w9, w9, w8
    add x10, x19, #3712
    add x10, x10, x8, lsl #6
    ldrb w11, [x10, #0]
    and w12, w11, #15
    ldrb w13, [sp, x12]
    orr w13, w13, w9
    strb w13, [sp, x12]
    lsr w12, w11, #4
    add x12, x12, #16
    ldrb w13, [sp, x12]
    orr w13, w13, w9
    strb w13, [sp, x12]
    ldrb w11, [x10, #1]
    and w12, w11, #15
    add x12, x12, #32
    ldrb w13, [sp, x12]
    orr w13, w13, w9
    strb w13, [sp, x12]
    lsr w12, w11, #4
    add x12, x12, #48
    ldrb w13, [sp, x12]
    orr w13, w13, w9
    strb w13, [sp, x12]
    add x8, x8, #1
    b .Lrc_ft_bl
.Lrc_ft_load:
    ldp q16, q17, [sp]
    ldp q18, q19, [sp, #32]
    add sp, sp, #64
    mov w8, #15
    dup v20.16b, w8
    movz x8, #0x0201
    movk x8, #0x0804, lsl #16
    movk x8, #0x2010, lsl #32
    movk x8, #0x8040, lsl #48
    dup v21.2d, x8
    mov x20, #0
    mov x26, #0
.Lrc_fa2_vl:
    add x8, x20, #33
    cmp x8, x22
    b.hi .Lrc_fa2_v16
    add x9, x21, x20
    ldp q0, q1, [x9]
    add x10, x9, #1
    ldp q2, q3, [x10]
    and v4.16b, v0.16b, v20.16b
    ushr v5.16b, v0.16b, #4
    and v6.16b, v2.16b, v20.16b
    ushr v7.16b, v2.16b, #4
    tbl v4.16b, {v16.16b}, v4.16b
    tbl v5.16b, {v17.16b}, v5.16b
    tbl v6.16b, {v18.16b}, v6.16b
    tbl v7.16b, {v19.16b}, v7.16b
    and v4.16b, v4.16b, v5.16b
    and v6.16b, v6.16b, v7.16b
    and v4.16b, v4.16b, v6.16b
    and v22.16b, v1.16b, v20.16b
    ushr v23.16b, v1.16b, #4
    and v24.16b, v3.16b, v20.16b
    ushr v25.16b, v3.16b, #4
    tbl v22.16b, {v16.16b}, v22.16b
    tbl v23.16b, {v17.16b}, v23.16b
    tbl v24.16b, {v18.16b}, v24.16b
    tbl v25.16b, {v19.16b}, v25.16b
    and v22.16b, v22.16b, v23.16b
    and v24.16b, v24.16b, v25.16b
    and v22.16b, v22.16b, v24.16b
    cmtst v4.16b, v4.16b, v4.16b
    cmtst v22.16b, v22.16b, v22.16b
    and v4.16b, v4.16b, v21.16b
    and v22.16b, v22.16b, v21.16b
    addp v4.16b, v4.16b, v22.16b
    addp v4.16b, v4.16b, v4.16b
    addp v4.16b, v4.16b, v4.16b
    fmov w11, s4
    cbnz w11, .Lrc_fa2_hit
    add x20, x20, #32
    b .Lrc_fa2_vl
.Lrc_fa2_v16:
    add x8, x20, #17
    cmp x8, x22
    b.hi .Lrc_fa_tl
    add x9, x21, x20
    ldr q0, [x9]
    ldr q2, [x9, #1]
    and v4.16b, v0.16b, v20.16b
    ushr v5.16b, v0.16b, #4
    and v6.16b, v2.16b, v20.16b
    ushr v7.16b, v2.16b, #4
    tbl v4.16b, {v16.16b}, v4.16b
    tbl v5.16b, {v17.16b}, v5.16b
    tbl v6.16b, {v18.16b}, v6.16b
    tbl v7.16b, {v19.16b}, v7.16b
    and v4.16b, v4.16b, v5.16b
    and v6.16b, v6.16b, v7.16b
    and v4.16b, v4.16b, v6.16b
    cmtst v4.16b, v4.16b, v4.16b
    and v4.16b, v4.16b, v21.16b
    movi v22.16b, #0
    addp v4.16b, v4.16b, v22.16b
    addp v4.16b, v4.16b, v4.16b
    addp v4.16b, v4.16b, v4.16b
    fmov w11, s4
    cbnz w11, .Lrc_fa2_hit16
    add x20, x20, #16
    b .Lrc_fa2_vl
.Lrc_fa2_hit:
    rbit w12, w11
    clz w12, w12
    sub w13, w11, #1
    and w11, w11, w13
    add x24, x20, x12
    mov x27, #0
.Lrc_fa2_bl:
    cmp x27, x23
    b.hs .Lrc_fa2_nx
    add x10, x19, #3968
    ldr x14, [x10, x27, lsl #3]
    add x15, x24, x14
    cmp x15, x22
    b.hi .Lrc_fa2_bnx
    add x9, x19, #3712
    add x9, x9, x27, lsl #6
    add x16, x21, x24
    cmp x14, #4
    b.lo .Lrc_fa2_bcmp
    cmp x14, #8
    b.hi .Lrc_fa2_bcmp
    ldr w0, [x16]
    ldr w1, [x9]
    cmp w0, w1
    b.ne .Lrc_fa2_bnx
    cmp x14, #4
    b.eq .Lrc_fa2_m
    sub x8, x14, #4
    ldr w0, [x16, x8]
    ldr w1, [x9, x8]
    cmp w0, w1
    b.ne .Lrc_fa2_bnx
    b .Lrc_fa2_m
.Lrc_fa2_bcmp:
    mov x8, #0
21: cmp x8, x14
    b.hs .Lrc_fa2_m
    ldrb w0, [x16, x8]
    ldrb w1, [x9, x8]
    cmp w0, w1
    b.ne .Lrc_fa2_bnx
    add x8, x8, #1
    b 21b
.Lrc_fa2_m:
    add x26, x26, #1
    add x8, x12, x14
    cmp x8, #32
    b.hs .Lrc_fa2_mjmp
    lsr w9, w11, w8
    cbz w9, .Lrc_fa2_adv32
    lsl w11, w9, w8
    b .Lrc_fa2_hit
.Lrc_fa2_mjmp:
    add x20, x24, x14
    b .Lrc_fa2_vl
.Lrc_fa2_bnx:
    add x27, x27, #1
    b .Lrc_fa2_bl
.Lrc_fa2_nx:
    cbnz w11, .Lrc_fa2_hit
.Lrc_fa2_adv32:
    add x20, x20, #32
    b .Lrc_fa2_vl

.Lrc_fa2_hit16:
    rbit w12, w11
    clz w12, w12
    sub w13, w11, #1
    and w11, w11, w13
    add x24, x20, x12
    mov x27, #0
.Lrc_fa2_bl16:
    cmp x27, x23
    b.hs .Lrc_fa2_nx16
    add x10, x19, #3968
    ldr x14, [x10, x27, lsl #3]
    add x15, x24, x14
    cmp x15, x22
    b.hi .Lrc_fa2_bnx16
    add x9, x19, #3712
    add x9, x9, x27, lsl #6
    add x16, x21, x24
    mov x8, #0
22: cmp x8, x14
    b.hs .Lrc_fa2_m16
    ldrb w0, [x16, x8]
    ldrb w1, [x9, x8]
    cmp w0, w1
    b.ne .Lrc_fa2_bnx16
    add x8, x8, #1
    b 22b
.Lrc_fa2_m16:
    add x26, x26, #1
    add x20, x24, x14
    b .Lrc_fa2_vl
.Lrc_fa2_bnx16:
    add x27, x27, #1
    b .Lrc_fa2_bl16
.Lrc_fa2_nx16:
    cbnz w11, .Lrc_fa2_hit16
    add x20, x20, #16
    b .Lrc_fa2_vl

.Lrc_fa_1byte:
    ldrb w8, [x19, #3712]
    dup v16.16b, w8
    add x10, x19, #3776
    ldrb w8, [x10]
    dup v17.16b, w8
    add x10, x19, #3840
    ldrb w8, [x10]
    dup v18.16b, w8
    add x10, x19, #3904
    ldrb w8, [x10]
    dup v19.16b, w8
    mov x20, #0
    mov x26, #0
.Lrc_fa_vl:
    add x8, x20, #32
    cmp x8, x22
    b.hi .Lrc_fa_v16
    add x9, x21, x20
    ldp q0, q1, [x9]
    cmeq v2.16b, v0.16b, v16.16b
    cmeq v3.16b, v0.16b, v17.16b
    cmeq v4.16b, v1.16b, v16.16b
    cmeq v5.16b, v1.16b, v17.16b
    orr v2.16b, v2.16b, v3.16b
    orr v4.16b, v4.16b, v5.16b
    cmp x23, #3
    b.lo 11f
    cmeq v3.16b, v0.16b, v18.16b
    cmeq v5.16b, v1.16b, v18.16b
    orr v2.16b, v2.16b, v3.16b
    orr v4.16b, v4.16b, v5.16b
    cmp x23, #4
    b.lo 11f
    cmeq v3.16b, v0.16b, v19.16b
    cmeq v5.16b, v1.16b, v19.16b
    orr v2.16b, v2.16b, v3.16b
    orr v4.16b, v4.16b, v5.16b
11: orr v6.16b, v2.16b, v4.16b
    shrn v6.8b, v6.8h, #4
    fmov x11, d6
    cbnz x11, .Lrc_fa_v32h
    add x20, x20, #32
    b .Lrc_fa_vl
.Lrc_fa_v32h:
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lrc_fa_hit
    add x20, x20, #16
    shrn v4.8b, v4.8h, #4
    fmov x11, d4
    cbnz x11, .Lrc_fa_hit
    add x20, x20, #16
    b .Lrc_fa_vl
.Lrc_fa_v16:
    add x8, x20, #16
    cmp x8, x22
    b.hi .Lrc_fa_tl
    ldr q0, [x21, x20]
    cmeq v2.16b, v0.16b, v16.16b
    cmeq v3.16b, v0.16b, v17.16b
    orr v2.16b, v2.16b, v3.16b
    cmp x23, #3
    b.lo 1f
    cmeq v3.16b, v0.16b, v18.16b
    orr v2.16b, v2.16b, v3.16b
    cmp x23, #4
    b.lo 1f
    cmeq v3.16b, v0.16b, v19.16b
    orr v2.16b, v2.16b, v3.16b
1:  shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lrc_fa_hit
    add x20, x20, #16
    b .Lrc_fa_vl
.Lrc_fa_hit:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x24, x20, x13
    mov x27, #0
.Lrc_fa_bl:
    cmp x27, x23
    b.hs .Lrc_fa_nx
    add x10, x19, #3968
    ldr x14, [x10, x27, lsl #3]
    add x15, x24, x14
    cmp x15, x22
    b.hi .Lrc_fa_bnx
    add x9, x19, #3712
    add x9, x9, x27, lsl #6
    add x16, x21, x24
    mov x8, #0
2:  cmp x8, x14
    b.hs .Lrc_fa_m
    ldrb w0, [x16, x8]
    ldrb w1, [x9, x8]
    cmp w0, w1
    b.ne .Lrc_fa_bnx
    add x8, x8, #1
    b 2b
.Lrc_fa_m:
    add x26, x26, #1
    add x20, x24, x14
    b .Lrc_fa_vl
.Lrc_fa_bnx:
    add x27, x27, #1
    b .Lrc_fa_bl
.Lrc_fa_nx:
    cbnz x11, .Lrc_fa_hit
    add x20, x20, #16
    b .Lrc_fa_vl
.Lrc_fa_tl:
    cmp x20, x22
    b.hs .Lrc_fa_done
    mov x27, #0
.Lrc_fa_tbl:
    cmp x27, x23
    b.hs .Lrc_fa_tnx
    add x10, x19, #3968
    ldr x14, [x10, x27, lsl #3]
    add x15, x20, x14
    cmp x15, x22
    b.hi 3f
    add x1, x19, #3712
    add x1, x1, x27, lsl #6
    add x0, x21, x20
    mov x2, x14
    mov x3, #0
    stp x14, xzr, [sp, #-16]!
    bl .Lr_lit_eq
    ldp x14, xzr, [sp], #16
    cbz w0, 3f
    add x26, x26, #1
    add x20, x20, x14
    b .Lrc_fa_tl
3:  add x27, x27, #1
    b .Lrc_fa_tbl
.Lrc_fa_tnx:
    add x20, x20, #1
    b .Lrc_fa_tl
.Lrc_fa_done:
    mov x0, x26
    b .Lr_exit

// Ultra-hot pinned NEON count loop for Tier 3 PF_LIT_PREFIX <literal><class>+ (e.g. "ERROR [0-9]+")
.Lrc_fast_pref:
    ldr x8, [x19, #10320]
    tbnz x8, #0, .Lrc_gen_entry     // icase -> general
    // Ensure states[0] is OP_CHAR (not leading OP_WB/OP_NWB from #374!)
    ldrb w8, [x19, #0]
    cmp w8, #1
    b.ne .Lrc_gen_entry
    ldr x21, [x19, #10256]
    ldr x22, [x19, #10296]
    add x23, x19, #3712
    ldr x24, [x19, #3968]
    cmp x24, x22
    b.hi .Lr_ret0
    // Detect <literal><byte-class>+ (states[L]=OP_CLASS(arg2=0), [L+1]=SPLIT(L,L+2), [L+2]=OP_MATCH)
    mov x25, #-1
    ldr x8, [x19, #10304]
    add x9, x24, #3
    cmp x8, x9
    b.ne .Lrc_fp_go
    add x10, x19, x24, lsl #3
    ldrb w11, [x10, #0]
    cmp w11, #3
    b.ne .Lrc_fp_go
    ldrb w11, [x10, #2]             // byte-only class
    cbnz w11, .Lrc_fp_go
    ldrb w11, [x10, #8]
    cmp w11, #4
    b.ne .Lrc_fp_go
    ldrh w12, [x10, #12]
    cmp w12, w24
    b.ne .Lrc_fp_go
    ldrh w12, [x10, #14]
    add w13, w24, #2
    cmp w12, w13
    b.ne .Lrc_fp_go
    ldrb w11, [x10, #16]
    cbnz w11, .Lrc_fp_go
    ldrb w12, [x10, #1]
    add x25, x19, #2048
    add x25, x25, x12, lsl #5
.Lrc_fp_go:
    cmp x25, #-1
    b.eq .Lrc_gen_entry
    sub x27, x22, x24
    cbz x27, .Lr_ret0
    sub x27, x27, #1
    sub x14, x24, #1
    ldrb w8, [x23, #0]
    dup v16.16b, w8
    ldrb w8, [x23, x14]
    dup v17.16b, w8
    // Detect pure [0-9] bitmap in x17 (1 = direct digit check, 0 = bitmap lookup)
    mov x17, #0
    ldr x8, [x25, #0]
    movz x9, #0x03FF, lsl #48
    cmp x8, x9
    b.ne .Lrc_fp_nd
    ldr x9, [x25, #8]
    ldr x10, [x25, #16]
    ldr x11, [x25, #24]
    orr x9, x9, x10
    orr x9, x9, x11
    cbnz x9, .Lrc_fp_nd
    mov x17, #1
.Lrc_fp_nd:
    movz x8, #0x0201
    movk x8, #0x0804, lsl #16
    movk x8, #0x2010, lsl #32
    movk x8, #0x8040, lsl #48
    dup v20.2d, x8
    mov x20, #0
    mov x26, #0
.Lrc_fp_vl:
    add x8, x20, #63
    cmp x8, x27
    b.hi .Lrc_fp_v16
    add x9, x21, x20
    ldp q0, q1, [x9]
    ldp q2, q3, [x9, #32]
    cmeq v0.16b, v0.16b, v16.16b
    cmeq v1.16b, v1.16b, v16.16b
    cmeq v2.16b, v2.16b, v16.16b
    cmeq v3.16b, v3.16b, v16.16b
    cbz x14, .Lrc_fp_c64
    add x10, x9, x14
    ldp q4, q5, [x10]
    ldp q6, q7, [x10, #32]
    cmeq v4.16b, v4.16b, v17.16b
    cmeq v5.16b, v5.16b, v17.16b
    cmeq v6.16b, v6.16b, v17.16b
    cmeq v7.16b, v7.16b, v17.16b
    and v0.16b, v0.16b, v4.16b
    and v1.16b, v1.16b, v5.16b
    and v2.16b, v2.16b, v6.16b
    and v3.16b, v3.16b, v7.16b
.Lrc_fp_c64:
    and v0.16b, v0.16b, v20.16b
    and v1.16b, v1.16b, v20.16b
    and v2.16b, v2.16b, v20.16b
    and v3.16b, v3.16b, v20.16b
    addp v0.16b, v0.16b, v1.16b
    addp v2.16b, v2.16b, v3.16b
    addp v0.16b, v0.16b, v2.16b
    addp v0.16b, v0.16b, v0.16b
    fmov x11, d0
    cbnz x11, .Lrc_fp_hit64
    add x20, x20, #64
    b .Lrc_fp_vl
.Lrc_fp_hit64:
    rbit x12, x11
    clz x12, x12
    sub x13, x11, #1
    and x11, x11, x13
    add x16, x20, x12
    add x9, x21, x16
    cmp x24, #4
    b.lo .Lrc_fp_m64b
    cmp x24, #8
    b.hi .Lrc_fp_m64b
    ldr w0, [x9]
    ldr w1, [x23]
    cmp w0, w1
    b.ne .Lrc_fp_nx64
    cmp x24, #4
    b.eq .Lrc_fp_c64ok
    sub x8, x24, #4
    ldr w0, [x9, x8]
    ldr w1, [x23, x8]
    cmp w0, w1
    b.ne .Lrc_fp_nx64
    b .Lrc_fp_c64ok
.Lrc_fp_m64b:
    mov x8, #1
11: cmp x8, x14
    b.hs .Lrc_fp_c64ok
    ldrb w0, [x9, x8]
    ldrb w1, [x23, x8]
    cmp w0, w1
    b.ne .Lrc_fp_nx64
    add x8, x8, #1
    b 11b
.Lrc_fp_c64ok:
    add x8, x16, x24
    bl .Lrc_fp_scan_cls
    cbz x0, .Lrc_fp_nx64
    add x26, x26, #1
    sub x9, x8, x20
    cmp x9, #64
    b.hs .Lrc_fp_m64jmp
    lsr x10, x11, x9
    cbz x10, .Lrc_fp_adv64
    lsl x11, x10, x9
    b .Lrc_fp_hit64
.Lrc_fp_m64jmp:
    mov x20, x8
    b .Lrc_fp_vl
.Lrc_fp_nx64:
    cbnz x11, .Lrc_fp_hit64
.Lrc_fp_adv64:
    add x20, x20, #64
    b .Lrc_fp_vl
.Lrc_fp_v16:
    add x8, x20, #15
    cmp x8, x27
    b.hi .Lrc_fp_tl
    add x9, x21, x20
    ldr q0, [x9]
    cmeq v2.16b, v0.16b, v16.16b
    cbz x14, .Lrc_fp_chk
    ldr q1, [x9, x14]
    cmeq v3.16b, v1.16b, v17.16b
    and v2.16b, v2.16b, v3.16b
.Lrc_fp_chk:
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lrc_fp_hit
    add x20, x20, #16
    b .Lrc_fp_vl
.Lrc_fp_hit:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x16, x20, x13
    mov x8, #1
    add x9, x21, x16
1:  cmp x8, x14
    b.hs 2f
    ldrb w0, [x9, x8]
    ldrb w1, [x23, x8]
    cmp w0, w1
    b.ne .Lrc_fp_nx
    add x8, x8, #1
    b 1b
2:  add x8, x16, x24
    bl .Lrc_fp_scan_cls
    cbz x0, .Lrc_fp_nx
    add x26, x26, #1
    mov x20, x8
    b .Lrc_fp_vl
.Lrc_fp_nx:
    cbnz x11, .Lrc_fp_hit
    add x20, x20, #16
    b .Lrc_fp_vl
.Lrc_fp_tl:
    cmp x20, x27
    b.hi .Lrc_fp_done
    add x0, x21, x20
    mov x1, x23
    mov x2, x24
    mov x3, #0
    bl .Lr_lit_eq
    cbz w0, 6f
    add x8, x20, x24
    bl .Lrc_fp_scan_cls
    cbz x0, 6f
    add x26, x26, #1
    mov x20, x8
    b .Lrc_fp_tl
6:  add x20, x20, #1
    b .Lrc_fp_tl
.Lrc_fp_done:
    mov x0, x26
    b .Lr_exit

// Shared leaf helper for <lit><class>+ run scan: x8=start, x21=text, x22=text_len, x25=class_ptr, x17=is_digit.
// Output: x0=1 if >=1 matching byte (with x8 advanced past run), else x0=0. Preserves x11..x27.
.Lrc_fp_scan_cls:
    cbnz x17, .Lrc_fpsc_d
    ldrb w0, [x21, x8]
    lsr w1, w0, #3
    and w2, w0, #7
    ldrb w3, [x25, x1]
    lsr w3, w3, w2
    tbz w3, #0, .Lrc_fpsc_no
    add x8, x8, #1
1:  cmp x8, x22
    b.hs .Lrc_fpsc_yes
    ldrb w0, [x21, x8]
    lsr w1, w0, #3
    and w2, w0, #7
    ldrb w3, [x25, x1]
    lsr w3, w3, w2
    tbz w3, #0, .Lrc_fpsc_yes
    add x8, x8, #1
    b 1b
.Lrc_fpsc_d:
    ldrb w0, [x21, x8]
    sub w1, w0, #48
    cmp w1, #9
    b.hi .Lrc_fpsc_no
    add x8, x8, #1
2:  cmp x8, x22
    b.hs .Lrc_fpsc_yes
    ldrb w0, [x21, x8]
    sub w1, w0, #48
    cmp w1, #9
    b.hi .Lrc_fpsc_yes
    add x8, x8, #1
    b 2b
.Lrc_fpsc_yes:
    mov x0, #1
    ret
.Lrc_fpsc_no:
    mov x0, #0
    ret

// Ultra-hot pinned NEON count loop for Tier 7 PF_FLAT_SEQ (e.g. "[0-9]{4}-[0-9]{2}-[0-9]{2}")
.Lrc_fast_flatseq:
    ldr x21, [x19, #10256]
    ldr x22, [x19, #10296]
    ldr x23, [x19, #3968]           // L (guaranteed 2..32 by analyzer)
    cmp x23, x22
    b.hi .Lr_ret0
    sub x27, x22, x23
    add x10, x19, #4000
    ldrb w24, [x10, #0]
    ldrb w8, [x10, #1]
    dup v16.16b, w8
    ldrb w25, [x10, #2]
    ldrb w8, [x10, #3]
    dup v17.16b, w8
    // Pre-check if ALL OP_CLASS states in [0..L-1] are pure [0-9]
    mov x17, #0
    movz x14, #0x03FF, lsl #48
    mov x8, #0
.Lrc_fs_pd:
    cmp x8, x23
    b.hs .Lrc_fs_pdy
    add x10, x19, x8, lsl #3
    ldrb w1, [x10, #0]
    cmp w1, #1                      // OP_CHAR
    b.eq .Lrc_fs_pdn
    ldrb w2, [x10, #1]
    add x3, x19, #2048
    add x3, x3, x2, lsl #5
    ldr x4, [x3, #0]
    cmp x4, x14
    b.ne .Lrc_fs_go
    ldr x4, [x3, #8]
    ldr x5, [x3, #16]
    ldr x6, [x3, #24]
    orr x4, x4, x5
    orr x4, x4, x6
    cbnz x4, .Lrc_fs_go
.Lrc_fs_pdn:
    add x8, x8, #1
    b .Lrc_fs_pd
.Lrc_fs_pdy:
    mov x17, #1
    cmp x23, #10
    b.ne .Lrc_fs_go
    cmp x24, #4
    b.ne .Lrc_fs_go
    cmp x25, #7
    b.ne .Lrc_fs_go
    ldrb w1, [x19, #0]
    cmp w1, #3
    b.ne .Lrc_fs_go
    ldrb w1, [x19, #8]
    cmp w1, #3
    b.ne .Lrc_fs_go
    ldrb w1, [x19, #16]
    cmp w1, #3
    b.ne .Lrc_fs_go
    ldrb w1, [x19, #24]
    cmp w1, #3
    b.ne .Lrc_fs_go
    ldrb w1, [x19, #40]
    cmp w1, #3
    b.ne .Lrc_fs_go
    ldrb w1, [x19, #48]
    cmp w1, #3
    b.ne .Lrc_fs_go
    ldrb w1, [x19, #64]
    cmp w1, #3
    b.ne .Lrc_fs_go
    ldrb w1, [x19, #72]
    cmp w1, #3
    b.ne .Lrc_fs_go
    // Shape DDDD[a1]DD[a2]DD matched: preload SWAR digit constants + 64B addp mask
    mov w4, #0x3030
    movk w4, #0x3030, lsl #16
    mov w5, #0x4646
    movk w5, #0x4646, lsl #16
    mov w6, #0x8080
    movk w6, #0x8080, lsl #16
    movz x8, #0x0201
    movk x8, #0x0804, lsl #16
    movk x8, #0x2010, lsl #32
    movk x8, #0x8040, lsl #48
    dup v20.2d, x8
    mov x20, #0
    mov x26, #0
.Lrc_fd_vl:
    add x8, x20, #63
    cmp x8, x27
    b.hi .Lrc_fd_v16
    add x9, x21, x20
    add x10, x9, #4
    ldp q0, q1, [x10]
    ldp q2, q3, [x10, #32]
    add x10, x9, #7
    ldp q4, q5, [x10]
    ldp q6, q7, [x10, #32]
    cmeq v0.16b, v0.16b, v16.16b
    cmeq v4.16b, v4.16b, v17.16b
    cmeq v1.16b, v1.16b, v16.16b
    cmeq v5.16b, v5.16b, v17.16b
    cmeq v2.16b, v2.16b, v16.16b
    cmeq v6.16b, v6.16b, v17.16b
    cmeq v3.16b, v3.16b, v16.16b
    cmeq v7.16b, v7.16b, v17.16b
    and v0.16b, v0.16b, v4.16b
    and v1.16b, v1.16b, v5.16b
    and v2.16b, v2.16b, v6.16b
    and v3.16b, v3.16b, v7.16b
    and v0.16b, v0.16b, v20.16b
    and v1.16b, v1.16b, v20.16b
    and v2.16b, v2.16b, v20.16b
    and v3.16b, v3.16b, v20.16b
    addp v0.16b, v0.16b, v1.16b
    addp v2.16b, v2.16b, v3.16b
    addp v0.16b, v0.16b, v2.16b
    addp v0.16b, v0.16b, v0.16b
    fmov x11, d0
    cbnz x11, .Lrc_fd_vh64
    add x20, x20, #64
    b .Lrc_fd_vl
.Lrc_fd_vh64:
    rbit x12, x11
    clz x12, x12
    sub x13, x11, #1
    and x11, x11, x13
    add x16, x20, x12
    add x9, x21, x16
    SWAR_CHECK_DATE .Lrc_fd_nx64
    add x26, x26, #1
    add x8, x12, #10
    cmp x8, #64
    b.hs .Lrc_fd_mjmp
    lsr x9, x11, x8
    cbz x9, .Lrc_fd_adv64
    lsl x11, x9, x8
    b .Lrc_fd_vh64
.Lrc_fd_mjmp:
    add x20, x16, #10
    b .Lrc_fd_vl
.Lrc_fd_nx64:
    cbnz x11, .Lrc_fd_vh64
.Lrc_fd_adv64:
    add x20, x20, #64
    b .Lrc_fd_vl
.Lrc_fd_v16:
    add x8, x20, #15
    cmp x8, x27
    b.hi .Lrc_fs_tl
    add x9, x21, x20
    ldr q0, [x9, #4]
    ldr q1, [x9, #7]
    cmeq v2.16b, v0.16b, v16.16b
    cmeq v3.16b, v1.16b, v17.16b
    and v2.16b, v2.16b, v3.16b
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lrc_fd_vh
    add x20, x20, #16
    b .Lrc_fd_vl
.Lrc_fd_vh:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x16, x20, x13
    add x9, x21, x16
    SWAR_CHECK_DATE .Lrc_fd_nx
    add x26, x26, #1
    add x20, x16, #10
    b .Lrc_fd_vl
.Lrc_fd_nx:
    cbnz x11, .Lrc_fd_vh
    add x20, x20, #16
    b .Lrc_fd_vl
.Lrc_fs_go:
    mov x20, #0
    mov x26, #0
.Lrc_fs_vl:
    add x8, x20, #31
    cmp x8, x27
    b.hi .Lrc_fs_v16
    add x9, x21, x20
    add x10, x9, x24
    ldp q0, q4, [x10]
    cmeq v2.16b, v0.16b, v16.16b
    cmeq v5.16b, v4.16b, v16.16b
    cmp x24, x25
    b.eq .Lrc_fs_c32
    add x10, x9, x25
    ldp q1, q6, [x10]
    cmeq v3.16b, v1.16b, v17.16b
    cmeq v7.16b, v6.16b, v17.16b
    and v2.16b, v2.16b, v3.16b
    and v5.16b, v5.16b, v7.16b
.Lrc_fs_c32:
    orr v6.16b, v2.16b, v5.16b
    shrn v6.8b, v6.8h, #4
    fmov x11, d6
    cbnz x11, .Lrc_fs_v32h
    add x20, x20, #32
    b .Lrc_fs_vl
.Lrc_fs_v32h:
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lrc_fs_vh
    add x20, x20, #16
    shrn v5.8b, v5.8h, #4
    fmov x11, d5
    cbnz x11, .Lrc_fs_vh
    add x20, x20, #16
    b .Lrc_fs_vl
.Lrc_fs_v16:
    add x8, x20, #15
    cmp x8, x27
    b.hi .Lrc_fs_tl
    add x9, x21, x20
    ldr q0, [x9, x24]
    cmeq v2.16b, v0.16b, v16.16b
    cmp x24, x25
    b.eq .Lrc_fs_vc
    ldr q1, [x9, x25]
    cmeq v3.16b, v1.16b, v17.16b
    and v2.16b, v2.16b, v3.16b
.Lrc_fs_vc:
    shrn v2.8b, v2.8h, #4
    fmov x11, d2
    cbnz x11, .Lrc_fs_vh
    add x20, x20, #16
    b .Lrc_fs_vl
.Lrc_fs_vh:
    rbit x12, x11
    clz x12, x12
    lsr x13, x12, #2
    mov x15, #0xF
    lsl x15, x15, x12
    bic x11, x11, x15
    add x16, x20, x13
    add x9, x21, x16
    mov x8, #0
    cbz x17, .Lrc_fs_ck
.Lrc_fs_dck:
    cmp x8, x23
    b.hs .Lrc_fs_m
    ldrb w0, [x9, x8]
    add x10, x19, x8, lsl #3
    ldrb w1, [x10, #0]
    cmp w1, #1
    b.eq .Lrc_fs_dch
    sub w2, w0, #48
    cmp w2, #9
    b.hi .Lrc_fs_nx
    add x8, x8, #1
    b .Lrc_fs_dck
.Lrc_fs_dch:
    ldrb w2, [x10, #1]
    cmp w0, w2
    b.ne .Lrc_fs_nx
    add x8, x8, #1
    b .Lrc_fs_dck
.Lrc_fs_ck:
    cmp x8, x23
    b.hs .Lrc_fs_m
    ldrb w0, [x9, x8]
    add x10, x19, x8, lsl #3
    ldrb w1, [x10, #0]
    cmp w1, #1
    b.eq .Lrc_fs_ch
    FLATSEQ_CLASS_TEST .Lrc_fs_nx
    add x8, x8, #1
    b .Lrc_fs_ck
.Lrc_fs_ch:
    ldrb w2, [x10, #1]
    cmp w0, w2
    b.ne .Lrc_fs_nx
    add x8, x8, #1
    b .Lrc_fs_ck
.Lrc_fs_m:
    add x26, x26, #1
    add x20, x16, x23
    b .Lrc_fs_vl
.Lrc_fs_nx:
    cbnz x11, .Lrc_fs_vh
    add x20, x20, #16
    b .Lrc_fs_vl
.Lrc_fs_tl:
    cmp x20, x27
    b.hi .Lrc_fs_done
    add x9, x21, x20
    mov x8, #0
.Lrc_fs_tck:
    cmp x8, x23
    b.hs .Lrc_fs_tm
    ldrb w0, [x9, x8]
    add x10, x19, x8, lsl #3
    ldrb w1, [x10, #0]
    cmp w1, #1
    b.eq .Lrc_fs_tch
    FLATSEQ_CLASS_TEST .Lrc_fs_tnx
    add x8, x8, #1
    b .Lrc_fs_tck
.Lrc_fs_tch:
    ldrb w2, [x10, #1]
    cmp w0, w2
    b.ne .Lrc_fs_tnx
    add x8, x8, #1
    b .Lrc_fs_tck
.Lrc_fs_tm:
    add x26, x26, #1
    add x20, x20, x23
    b .Lrc_fs_tl
.Lrc_fs_tnx:
    add x20, x20, #1
    b .Lrc_fs_tl
.Lrc_fs_done:
    mov x0, x26
    b .Lr_exit

// op 4: findAll(pat, text, out_vec) -> out_vec (Vec<str>)
.Lr_op_find_all:
    mov x20, #0                     // pos
    ldr x21, [x19, #10296]          // text_len
.Lrofa_l:
    mov x0, x20
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lr_ret_arg3
    mov x22, x0
    mov x23, x1
    sub x24, x23, x22
    add x0, x24, #1
    ldr x8, [x19, #10272]
    blr x8
    mov x25, x0
    ldr x1, [x19, #10256]
    add x1, x1, x22
    mov x2, x24
    bl .Lr_memcpy
    strb wzr, [x25, x24]
    ldr x0, [x19, #10264]
    mov x1, x25
    mov x2, #8
    ldr x8, [x19, #10280]
    blr x8
    cmp x23, x22
    b.hi .Lrofa_adv
    // Zero-length match: advance past one UTF-8 codepoint (#189)
    cmp x22, x21
    b.hs .Lr_ret_arg3
    mov x0, x22
    bl .Lr_utf8_next
    mov x20, x0
    b .Lrofa_l
.Lrofa_adv:
    mov x20, x23
    b .Lrofa_l

// op 5: replace(pat, text, repl) -> str
.Lr_op_replace:
    mov x0, #0
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lr_ret_text
    mov x20, x0
    mov x21, x1
    ldr x0, [x19, #10264]
    bl .Lr_strlen
    mov x22, x0
    ldr x23, [x19, #10296]
    sub x8, x21, x20
    sub x24, x23, x8
    add x24, x24, x22
    add x0, x24, #1
    ldr x8, [x19, #10272]
    blr x8
    mov x25, x0
    ldr x1, [x19, #10256]
    mov x2, x20
    bl .Lr_memcpy
    add x0, x25, x20
    ldr x1, [x19, #10264]
    mov x2, x22
    bl .Lr_memcpy
    add x0, x25, x20
    add x0, x0, x22
    ldr x1, [x19, #10256]
    add x1, x1, x21
    sub x2, x23, x21
    bl .Lr_memcpy
    strb wzr, [x25, x24]
    mov x0, x25
    b .Lr_exit

// op 6: replaceAll(pat, text, repl) -> str
// Single-pass! Buffers up to 128 (m_start, m_end) spans on stack for exact-size allocation;
// switches to a single-pass growing output buffer when >128 matches so text is NEVER searched twice (#377).
.Lr_op_replace_all:
    ldr x0, [x19, #10264]
    bl .Lr_strlen
    str x0, [x19, #10368]           // repl_len
    sub sp, sp, #2048               // spans[128] = 128 * 16 bytes
    str xzr, [sp]                   // touch page
    mov x20, #0                     // search_pos
    ldr x21, [x19, #10296]          // text_len
    mov x22, #0                     // match_count (0..128)
    mov x23, #0                     // total_mlen
.Lra1_l:
    mov x0, x20
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lra1_exact
    cmp x22, #128
    b.hs .Lra1_overflow             // >128 matches: switch to single-pass growing buffer!
    add x8, sp, x22, lsl #4
    stp x0, x1, [x8]
    add x22, x22, #1
    sub x8, x1, x0
    add x23, x23, x8
    cmp x1, x0
    b.hi .Lra1_adv
    cmp x0, x21
    b.hs .Lra1_exact
    bl .Lr_utf8_next                // advance past one UTF-8 codepoint (#189)
    mov x20, x0
    b .Lra1_l
.Lra1_adv:
    mov x20, x1
    b .Lra1_l

.Lra1_exact:
    // All matches (<= 128) fit in stack buffer: exact-size allocation + zero second search!
    cbz x22, .Lra_no_match
    ldr x24, [x19, #10368]          // repl_len
    mul x8, x22, x24
    sub x25, x21, x23
    add x25, x25, x8                // out_len
    add x0, x25, #1
    ldr x8, [x19, #10272]
    blr x8
    str x0, [x19, #10376]           // out_buf
    mov x26, x0                     // dst cursor
    mov x27, #0                     // prev_end
    mov x20, #0                     // span idx
.Lra_ex_l:
    cmp x20, x22
    b.hs .Lra_ex_tail
    add x8, sp, x20, lsl #4
    ldp x23, x25, [x8]              // x23 = m_start, x25 = m_end
    sub x2, x23, x27
    cbz x2, 1f
    mov x0, x26
    ldr x1, [x19, #10256]
    add x1, x1, x27
    bl .Lr_memcpy
    sub x2, x23, x27
    add x26, x26, x2
1:  cbz x24, 2f
    mov x0, x26
    ldr x1, [x19, #10264]
    mov x2, x24
    bl .Lr_memcpy
    add x26, x26, x24
2:  mov x27, x25
    add x20, x20, #1
    b .Lra_ex_l
.Lra_ex_tail:
    sub x2, x21, x27
    cbz x2, 3f
    mov x0, x26
    ldr x1, [x19, #10256]
    add x1, x1, x27
    bl .Lr_memcpy
    sub x2, x21, x27
    add x26, x26, x2
3:  strb wzr, [x26]
    add sp, sp, #2048
    ldr x0, [x19, #10376]
    b .Lr_exit

.Lra_no_match:
    add sp, sp, #2048
    b .Lr_ret_text

.Lra1_overflow:
    // Match #129 is in (x0=m_start, x1=m_end). Flush spans[0..127] into growing out_buf,
    // then continue single-pass streaming without ever re-searching!
    str x0, [x19, #10384]           // save pending m_start
    str x1, [x19, #10392]           // save pending m_end
    ldr x24, [x19, #10368]          // repl_len
    // Initial capacity: max(text_len + 256, 128 * repl_len + text_len + 256) if expanding, else text_len + 256
    lsl x8, x24, #7                 // 128 * repl_len
    cmp x8, x23
    b.ls 1f
    add x25, x21, x8                // expanding: text_len + 128 * repl_len + 256
    add x25, x25, #256
    b 2f
1:  add x25, x21, #256              // shrinking/equal: text_len + 256 (never needs grow!)
2:  mov x0, x25                     // cap
    ldr x8, [x19, #10272]
    blr x8
    str x0, [x19, #10376]           // out_buf (base)
    mov x26, #0                     // out_len
    mov x27, #0                     // prev_end
    // Flush the 128 buffered spans into out_buf (guaranteed to fit initial cap!)
    mov x20, #0
.Lra_fl_l:
    cmp x20, #128
    b.hs .Lra_fl_done
    add x8, sp, x20, lsl #4
    ldp x22, x23, [x8]              // m_start, m_end
    sub x2, x22, x27                // gap
    cbz x2, 3f
    ldr x0, [x19, #10376]
    add x0, x0, x26
    ldr x1, [x19, #10256]
    add x1, x1, x27
    bl .Lr_memcpy
    sub x2, x22, x27
    add x26, x26, x2
3:  cbz x24, 4f
    ldr x0, [x19, #10376]
    add x0, x0, x26
    ldr x1, [x19, #10264]
    mov x2, x24
    bl .Lr_memcpy
    add x26, x26, x24
4:  mov x27, x23
    add x20, x20, #1
    b .Lra_fl_l

.Lra_fl_done:
    // Release stack spans buffer before streaming remaining matches
    add sp, sp, #2048
    ldr x22, [x19, #10384]          // pending m_start
    ldr x23, [x19, #10392]          // pending m_end
    b .Lra_st_emit

.Lra_st_l:
    mov x0, x20
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lra_st_tail
    mov x22, x0
    mov x23, x1
.Lra_st_emit:
    // Ensure out_len + gap + repl_len + 1 <= cap (x25)
    sub x8, x22, x27                // gap
    add x9, x26, x8
    add x9, x9, x24
    add x9, x9, #1                  // needed
    cmp x9, x25
    b.ls .Lra_st_cp
    // Grow out_buf: new_cap = max(cap * 2, needed + 256)
    lsl x25, x25, #1
    add x10, x9, #256
    cmp x25, x10
    csel x25, x10, x25, lo
    mov x0, x25
    ldr x8, [x19, #10272]
    blr x8
    mov x20, x0                     // new_buf
    ldr x1, [x19, #10376]           // old_buf
    mov x2, x26                     // out_len
    bl .Lr_memcpy
    str x20, [x19, #10376]
.Lra_st_cp:
    sub x2, x22, x27
    cbz x2, 5f
    ldr x0, [x19, #10376]
    add x0, x0, x26
    ldr x1, [x19, #10256]
    add x1, x1, x27
    bl .Lr_memcpy
    sub x2, x22, x27
    add x26, x26, x2
5:  cbz x24, 6f
    ldr x0, [x19, #10376]
    add x0, x0, x26
    ldr x1, [x19, #10264]
    mov x2, x24
    bl .Lr_memcpy
    add x26, x26, x24
6:  mov x27, x23
    cmp x23, x22
    b.hi .Lra_st_adv
    cmp x22, x21
    b.hs .Lra_st_tail
    mov x0, x22
    bl .Lr_utf8_next
    mov x20, x0
    b .Lra_st_l
.Lra_st_adv:
    mov x20, x23
    b .Lra_st_l

.Lra_st_tail:
    sub x8, x21, x27                // tail_len
    add x9, x26, x8
    add x9, x9, #1
    cmp x9, x25
    b.ls .Lra_st_tcp
    mov x25, x9
    mov x0, x25
    ldr x8, [x19, #10272]
    blr x8
    mov x20, x0
    ldr x1, [x19, #10376]
    mov x2, x26
    bl .Lr_memcpy
    str x20, [x19, #10376]
.Lra_st_tcp:
    sub x2, x21, x27
    cbz x2, 7f
    ldr x0, [x19, #10376]
    add x0, x0, x26
    ldr x1, [x19, #10256]
    add x1, x1, x27
    bl .Lr_memcpy
    sub x2, x21, x27
    add x26, x26, x2
7:  ldr x0, [x19, #10376]
    strb wzr, [x0, x26]
    b .Lr_exit

// op 7: split(pat, text, out_vec) -> out_vec (Vec<str>)
.Lr_op_split:
    mov x20, #0                     // search_pos
    mov x27, #0                     // prev_end
    ldr x21, [x19, #10296]          // text_len
.Lros_l:
    mov x0, x20
    bl .Lr_find_next
    cmp x0, #-1
    b.eq .Lros_tail
    mov x22, x0
    mov x23, x1
    // Zero-length match at text_len: stop before pushing a duplicate empty tail (#317).
    // Zero-length match at prev_end: advance past one UTF-8 codepoint (#189).
    cmp x22, x23
    b.ne .Lros_emit
    cmp x22, x21
    b.hs .Lros_tail
    cmp x22, x27
    b.ne .Lros_emit
    mov x0, x22
    bl .Lr_utf8_next
    mov x20, x0
    b .Lros_l
.Lros_emit:
    sub x24, x22, x27
    add x0, x24, #1
    ldr x8, [x19, #10272]
    blr x8
    mov x25, x0
    ldr x1, [x19, #10256]
    add x1, x1, x27
    mov x2, x24
    bl .Lr_memcpy
    strb wzr, [x25, x24]
    ldr x0, [x19, #10264]
    mov x1, x25
    mov x2, #8
    ldr x8, [x19, #10280]
    blr x8
    mov x27, x23
    cmp x23, x22
    b.hi .Lros_adv
    cmp x22, x21
    b.hs .Lros_tail
    mov x0, x22
    bl .Lr_utf8_next
    mov x20, x0
    b .Lros_l
.Lros_adv:
    mov x20, x23
    b .Lros_l
.Lros_tail:
    sub x24, x21, x27
    add x0, x24, #1
    ldr x8, [x19, #10272]
    blr x8
    mov x25, x0
    ldr x1, [x19, #10256]
    add x1, x1, x27
    mov x2, x24
    bl .Lr_memcpy
    strb wzr, [x25, x24]
    ldr x0, [x19, #10264]
    mov x1, x25
    mov x2, #8
    ldr x8, [x19, #10280]
    blr x8
    b .Lr_ret_arg3
