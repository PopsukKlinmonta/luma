// compiler/backend/arm64/json_blob.s
// Pure-Assembly ARM64 NEON SIMD RFC-8259 JSON Engine (zero libc, zero syscalls, 0 relocations)
//
// Entry: _luma_a64_json_op(x0=op, x1=s, x2=arg1, x3=arg2, x4=out_opt, x5=alloc_fn) -> x0
//   op 0:  validate(s) -> bool (0/1)
//   op 1:  has(s, key) -> bool (0/1)
//   op 2:  getStr(s, key, out_opt) -> out_opt (str?)
//   op 3:  getInt(s, key, out_opt) -> out_opt (i64?)
//   op 4:  getFloat(s, key, out_opt) -> out_opt (f64?)
//   op 5:  getBool(s, key, out_opt) -> out_opt (bool?)
//   op 6:  getRaw(s, key, out_opt) -> out_opt (str?)
//   op 7:  getPath(s, path, out_opt) -> out_opt (str?)
//   op 8:  arrayLen(s) -> i64 (-1 if not array)
//   op 9:  arrayGet(s, idx, out_opt) -> out_opt (str?)
//   op 10: stringifyStr(s) -> str
//   op 11: minify(s) -> str
//   op 12: countMatches(ndjson, key, val) -> i64
.text
.p2align 2
.globl _luma_a64_json_start
_luma_a64_json_start:
    // Zero-stack leaf fast path for op 0 (validate)! ZERO callee-save pushes/pops!
    cbz x0, .Lj_op_validate_leaf

    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    stp x23, x24, [sp, #-16]!
    stp x25, x26, [sp, #-16]!
    stp x27, x28, [sp, #-16]!

    mov x19, x0                     // op
    mov x20, x1                     // s
    mov x21, x2                     // arg1
    mov x22, x3                     // arg2
    mov x23, x4                     // out_opt
    mov x24, x5                     // alloc_fn

    cmp x19, #1
    b.eq .Lj_op_has
    cmp x19, #2
    b.eq .Lj_op_getstr
    cmp x19, #3
    b.eq .Lj_op_getint
    cmp x19, #7
    b.eq .Lj_op_getpath

    // Compute slen via hybrid GPR-SWAR (zero NEON->GP stall on short JSON!) -> 16B NEON for >64B
    mov x0, x20
    bl .Lj_strlen
    mov x25, x0                     // x25 = slen
    add x26, x20, x25               // x26 = s_end

    cmp x19, #4
    b.eq .Lj_op_getfloat
    cmp x19, #5
    b.eq .Lj_op_getbool
    cmp x19, #6
    b.eq .Lj_op_getraw
    cmp x19, #8
    b.eq .Lj_op_arrlen
    cmp x19, #9
    b.eq .Lj_op_arrget
    cmp x19, #10
    b.eq .Lj_op_stringify
    cmp x19, #11
    b.eq .Lj_op_minify
    cmp x19, #12
    b.eq .Lj_op_count
    mov x0, #0
    b .Lj_exit

// ============================================================================
// Core Helpers
// ============================================================================

// .Lj_strlen(x0=s) -> x0=len (hybrid: 8B GPR SWAR for short strings -> 16B NEON for long!)
.Lj_strlen:
    mov x8, x0
    mov x10, #0x0101010101010101
    mov x11, #0x8080808080808080
.Ljsl_al:
    tst x8, #7
    b.eq .Ljsl_g
    ldrb w9, [x8]
    cbz w9, .Ljsl_d
    add x8, x8, #1
    b .Ljsl_al
.Ljsl_g:
    // Fast 8B GPR SWAR (zero NEON->GP stall!) up to 64 bytes
    mov x12, #8
.Ljsl_gl:
    ldr x9, [x8]
    sub x13, x9, x10
    bic x13, x13, x9
    tst x13, x11
    b.ne .Ljsl_gh
    add x8, x8, #8
    subs x12, x12, #1
    b.ne .Ljsl_gl
    // >64B: switch to 16B NEON aligned scan
    tst x8, #8
    b.eq .Ljsl_v
    ldr x9, [x8]
    sub x13, x9, x10
    bic x13, x13, x9
    tst x13, x11
    b.ne .Ljsl_gh
    add x8, x8, #8
.Ljsl_v:
    ldr q0, [x8]
    cmeq v0.16b, v0.16b, #0
    shrn v0.8b, v0.8h, #4
    fmov x9, d0
    cbnz x9, .Ljsl_h
    add x8, x8, #16
    b .Ljsl_v
.Ljsl_gh:
    and x13, x13, x11
    rbit x13, x13
    clz x13, x13
    add x8, x8, x13, lsr #3
    sub x0, x8, x0
    ret
.Ljsl_h:
    rbit x9, x9
    clz x9, x9
    add x8, x8, x9, lsr #2
.Ljsl_d:
    sub x0, x8, x0
    ret

// .Lj_skip_ws(x0=p, x1=end) -> x0=p (clobbers w8)
.Lj_skip_ws:
    cmp x0, x1
    b.hs .Lsw_ret
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Lsw_ret                   // 1-branch fast exit for all printable ASCII > ' '!
    b.eq .Lsw_adv
    cmp w8, #10
    b.eq .Lsw_adv
    cmp w8, #13
    b.eq .Lsw_adv
    cmp w8, #9
    b.ne .Lsw_ret
.Lsw_adv:
    add x0, x0, #1
    b .Lj_skip_ws
.Lsw_ret:
    ret

// .Lj_memcpy(x0=dst, x1=src, x2=n) (clobbers x0..x3, v0)
.Lj_memcpy:
    cmp x2, #16
    b.lo .Ljmc_8
.Ljmc_16:
    ldr q0, [x1], #16
    str q0, [x0], #16
    sub x2, x2, #16
    cmp x2, #16
    b.hs .Ljmc_16
.Ljmc_8:
    cmp x2, #8
    b.lo .Ljmc_1
    ldr x3, [x1], #8
    str x3, [x0], #8
    sub x2, x2, #8
.Ljmc_1:
    cbz x2, .Ljmc_r
.Ljmc_b:
    ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne .Ljmc_b
.Ljmc_r:
    ret

// .Lj_skip_str(x0=p_at_quote, x1=end, x2=strict_validate) -> x0=after_closing_quote or 0 on error
// Zero-stall ccmp scan: 1 branch/byte, ZERO dependent L1D loads!
.Lj_skip_str:
    cmp x0, x1
    b.hs .Ljss_err
    ldrb w8, [x0]
    cmp w8, #34
    b.ne .Ljss_err
    add x0, x0, #1
    mov w14, #34
    mov w15, #92
.Ljss_loop:
.Ljss_scalar:
    cmp x0, x1
    b.hs .Ljss_err
    ldrb w8, [x0], #1
    sub w9, w8, #32
    cmp w9, #95
    ccmp w8, w14, #4, ls
    ccmp w8, w15, #4, ne
    b.ne .Ljss_scalar
    cmp w8, #34                     // '"'
    b.eq .Ljss_ok
    cmp w8, #92                     // '\\'
    b.eq .Ljss_esc
    cmp w8, #0x80
    b.hs .Ljss_utf8
    cbnz x2, .Ljss_err              // strict rejects 0x00..0x1F
    cbz w8, .Ljss_err
    b .Ljss_scalar
.Ljss_utf8:
    cbz x2, .Ljss_scalar            // non-strict ignores UTF-8 bytes
    stp x29, x30, [sp, #-16]!
    bl .Lj_val_utf8_nul
    ldp x29, x30, [sp], #16
    cbz x0, .Ljss_err
    cmp x0, x1
    b.hi .Ljss_err
    b .Ljss_scalar
.Ljss_esc:
    cmp x0, x1
    b.hs .Ljss_err
    ldrb w8, [x0]
    cbz x2, .Ljss_esc_fast
    // Strict RFC 8259 escape check: " \ / b f n r t u
    cmp w8, #34
    b.eq .Ljss_esc_1
    cmp w8, #92
    b.eq .Ljss_esc_1
    cmp w8, #47
    b.eq .Ljss_esc_1
    cmp w8, #98
    b.eq .Ljss_esc_1 // 'b'
    cmp w8, #102
    b.eq .Ljss_esc_1 // 'f'
    cmp w8, #110
    b.eq .Ljss_esc_1 // 'n'
    cmp w8, #114
    b.eq .Ljss_esc_1 // 'r'
    cmp w8, #116
    b.eq .Ljss_esc_1 // 't'
    cmp w8, #117
    b.ne .Ljss_err // 'u'
    // Validate 4 hex digits
    add x9, x0, #5
    cmp x9, x1
    b.hi .Ljss_err
    mov x10, #1
.Ljss_uhex:
    ldrb w8, [x0, x10]
    sub w11, w8, #48
    cmp w11, #9
    b.ls .Ljss_uok
    orr w11, w8, #32
    sub w11, w11, #97
    cmp w11, #5
    b.hi .Ljss_err
.Ljss_uok:
    add x10, x10, #1
    cmp x10, #5
    b.lo .Ljss_uhex
    add x0, x0, #5
    b .Ljss_loop
.Ljss_esc_fast:
.Ljss_esc_1:
    add x0, x0, #1
    b .Ljss_loop
.Ljss_ok:
    ret
.Ljss_err:
    mov x0, #0
    ret

// .Lj_skip_val(x0=p, x1=end, x2=strict, x3=depth) -> x0=after_val or 0 on error
// Leaf fast path for ALL scalar values (string, number, true, false, null) — ZERO stack traffic!
.Lj_skip_val:
    // Inline skip_ws fast check
    cmp x0, x1
    b.hs .Ljsv_err
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Ljsv_disp
.Ljsv_ws:
    cmp w8, #32
    b.eq 1f
    cmp w8, #10
    b.eq 1f
    cmp w8, #13
    b.eq 1f
    cmp w8, #9
    b.ne .Ljsv_disp
1:  add x0, x0, #1
    cmp x0, x1
    b.hs .Ljsv_err
    ldrb w8, [x0]
    b .Ljsv_ws
.Ljsv_disp:
    cmp w8, #34
    b.eq .Lj_skip_str               // tail-call leaf string skip!
    cmp w8, #123
    b.eq .Ljsv_obj_entry            // '{'
    cmp w8, #91
    b.eq .Ljsv_arr_entry            // '['
    cmp w8, #116
    b.eq .Ljsv_true_leaf            // 't'
    cmp w8, #102
    b.eq .Ljsv_false_leaf           // 'f'
    cmp w8, #110
    b.eq .Ljsv_null_leaf            // 'n'
    // Number (leaf, zero stack traffic!)
    cmp w8, #45                     // '-'
    b.ne .Ljsv_num_d
    add x0, x0, #1
    cmp x0, x1
    b.hs .Ljsv_err
    ldrb w8, [x0]
.Ljsv_num_d:
    cmp w8, #48                     // '0'
    b.eq .Ljsv_num_zero
    sub w9, w8, #49
    cmp w9, #8                      // '1'..'9'
    b.hi .Ljsv_err
    add x0, x0, #1
.Ljsv_num_int:
    cmp x0, x1
    b.hs .Ljsv_ret_leaf
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljsv_num_frac
    add x0, x0, #1
    b .Ljsv_num_int
.Ljsv_num_zero:
    add x0, x0, #1
    cmp x0, x1
    b.hs .Ljsv_ret_leaf
    ldrb w8, [x0]
.Ljsv_num_frac:
    cmp w8, #46                     // '.'
    b.ne .Ljsv_num_exp
    add x0, x0, #1
    cmp x0, x1
    b.hs .Ljsv_err
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljsv_err
    add x0, x0, #1
.Ljsv_num_fl:
    cmp x0, x1
    b.hs .Ljsv_ret_leaf
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljsv_num_exp
    add x0, x0, #1
    b .Ljsv_num_fl
.Ljsv_num_exp:
    orr w9, w8, #32
    cmp w9, #101                    // 'e'/'E'
    b.ne .Ljsv_ret_leaf
    add x0, x0, #1
    cmp x0, x1
    b.hs .Ljsv_err
    ldrb w8, [x0]
    cmp w8, #43
    b.eq .Ljsv_exp_s
    cmp w8, #45
    b.ne .Ljsv_exp_d
.Ljsv_exp_s:
    add x0, x0, #1
    cmp x0, x1
    b.hs .Ljsv_err
    ldrb w8, [x0]
.Ljsv_exp_d:
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljsv_err
    add x0, x0, #1
.Ljsv_exp_l:
    cmp x0, x1
    b.hs .Ljsv_ret_leaf
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljsv_ret_leaf
    add x0, x0, #1
    b .Ljsv_exp_l
.Ljsv_true_leaf:
    add x9, x0, #4
    cmp x9, x1
    b.hi .Ljsv_err
    ldr w8, [x0]
    mov w9, #0x7274
    movk w9, #0x6575, lsl #16
    cmp w8, w9
    b.ne .Ljsv_err
    add x0, x0, #4
.Ljsv_ret_leaf:
    ret
.Ljsv_null_leaf:
    add x9, x0, #4
    cmp x9, x1
    b.hi .Ljsv_err
    ldr w8, [x0]
    mov w9, #0x756E
    movk w9, #0x6C6C, lsl #16
    cmp w8, w9
    b.ne .Ljsv_err
    add x0, x0, #4
    ret
.Ljsv_false_leaf:
    add x9, x0, #5
    cmp x9, x1
    b.hi .Ljsv_err
    ldr w8, [x0]
    mov w9, #0x6166
    movk w9, #0x736C, lsl #16
    cmp w8, w9
    b.ne .Ljsv_err
    ldrb w8, [x0, #4]
    cmp w8, #101
    b.ne .Ljsv_err
    add x0, x0, #5
    ret
.Ljsv_obj_entry:
    cbz x2, .Ljsv_fast_container
    cmp x3, #128
    b.hs .Ljsv_err
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    b .Ljsv_obj
.Ljsv_arr_entry:
    cbz x2, .Ljsv_fast_container
    cmp x3, #128
    b.hs .Ljsv_err
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    b .Ljsv_arr

// Flat non-recursive container skip for non-strict mode (x2 == 0).
// Entry .Ljsv_fast_container loads pinned SWAR regs x14..x17; .Ljsv_fc_pinned reuses them!
.Ljsv_fast_container:
    mov x14, #0x0101010101010101    // M01
    mov x15, #0x2222222222222222    // M22 ('"')
    movz x16, #0x5C5C
    movk x16, #0x5C5C, lsl #16
    movk x16, #0x5C5C, lsl #32
    movk x16, #0x5C5C, lsl #48      // M5C ('\\')
    mov x17, #0x8080808080808080    // M80
.Ljsv_fc_pinned:
    cmp w8, #123
    cset x1, eq                     // 64-bit bitstack (bit 0: 1='{', 0='[')
    mov x9, #1                      // depth = 1
    add x0, x0, #1                  // past opening '{' or '['
    mov w4, #34
    mov w5, #91
    mov w6, #93
    mov w7, #123
    mov w12, #125
.Lfc_sc:
    ldrb w8, [x0], #1
    cbz w8, .Ljsv_err
    cmp w8, w4
    ccmp w8, w5, #4, ne
    ccmp w8, w6, #4, ne
    ccmp w8, w7, #4, ne
    ccmp w8, w12, #4, ne
    b.ne .Lfc_sc
    cmp w8, w4                      // '"'
    b.eq .Lfc_sc_str
    cmp w8, w7                      // '{'
    b.eq .Lfc_sc_ob
    cmp w8, w5                      // '['
    b.eq .Lfc_sc_oa
    cmp w8, w12                     // '}'
    b.eq .Lfc_sc_cb
    // ']'
    tbnz x1, #0, .Ljsv_err
    lsr x1, x1, #1
    subs x9, x9, #1
    b.ne .Lfc_sc
    ret
.Lfc_sc_cb:
    tbz x1, #0, .Ljsv_err
    lsr x1, x1, #1
    subs x9, x9, #1
    b.ne .Lfc_sc
    ret
.Lfc_sc_ob:
    cmp x9, #64
    b.hs .Lfc_deep_ob
    lsl x1, x1, #1
    orr x1, x1, #1
    add x9, x9, #1
    b .Lfc_sc
.Lfc_sc_oa:
    cmp x9, #64
    b.hs .Lfc_deep_oa
    lsl x1, x1, #1
    add x9, x9, #1
    b .Lfc_sc
.Lfc_deep_ob:
    mov x2, #1
    b .Lfc_deep_init
.Lfc_deep_oa:
    mov x2, #0
.Lfc_deep_init:
    // Spill 64-bit bitstack to 512-byte stack bitset (exact {}/[] up to depth 4096, unlimited beyond)
    sub sp, sp, #512
    rbit x1, x1
    str x1, [sp]
    str x2, [sp, #8]
    mov x9, #65
.Lfc_dsc:
    ldrb w8, [x0], #1
    cbz w8, .Lfc_derr
    cmp w8, w4
    ccmp w8, w5, #4, ne
    ccmp w8, w6, #4, ne
    ccmp w8, w7, #4, ne
    ccmp w8, w12, #4, ne
    b.ne .Lfc_dsc
    cmp w8, w4                      // '"'
    b.eq .Lfc_dstr
    cmp w8, w7                      // '{'
    b.eq .Lfc_dob
    cmp w8, w5                      // '['
    b.eq .Lfc_doa
    sub x9, x9, #1
    cmp x9, #4096
    b.hs .Lfc_dcl_ok
    lsr x10, x9, #6
    ldr x11, [sp, x10, lsl #3]
    lsr x11, x11, x9
    cmp w8, w12
    cset x2, eq
    eor x11, x11, x2
    tbnz x11, #0, .Lfc_derr
.Lfc_dcl_ok:
    cbnz x9, .Lfc_dsc
    add sp, sp, #512
    ret
.Lfc_dob:
    cmp x9, #4096
    b.hs 1f
    lsr x10, x9, #6
    ldr x11, [sp, x10, lsl #3]
    mov x2, #1
    lsl x2, x2, x9
    orr x11, x11, x2
    str x11, [sp, x10, lsl #3]
1:  add x9, x9, #1
    b .Lfc_dsc
.Lfc_doa:
    cmp x9, #4096
    b.hs 2f
    lsr x10, x9, #6
    ldr x11, [sp, x10, lsl #3]
    mov x2, #1
    lsl x2, x2, x9
    bic x11, x11, x2
    str x11, [sp, x10, lsl #3]
2:  add x9, x9, #1
    b .Lfc_dsc
.Lfc_dstr:
    mov w13, #92
.Lfc_dstr_l:
    ldrb w8, [x0], #1
    cbz w8, .Lfc_derr
    cmp w8, w4
    ccmp w8, w13, #4, ne
    b.ne .Lfc_dstr_l
    cmp w8, w4
    b.eq .Lfc_dsc
    ldrb w8, [x0], #1
    cbz w8, .Lfc_derr
    b .Lfc_dstr_l
.Lfc_derr:
    add sp, sp, #512
    mov x0, #0
    ret
.Lfc_sc_str:
    // Page-safe 8B GPR SWAR string skip (0x00, '"', '\\') — ZERO reload, ZERO memory re-read!
    and x10, x0, #4095
    cmp x10, #4088
    b.hi .Lfc_sc_str_b
    ldr x8, [x0]
    sub x10, x8, x14
    bic x10, x10, x8                // == 0x00
    eor x11, x8, x15
    sub x3, x11, x14
    bic x3, x3, x11                 // x3 = '"' mask
    orr x10, x10, x3
    eor x11, x8, x16
    sub x13, x11, x14
    bic x13, x13, x11               // == '\\'
    orr x10, x10, x13
    ands x10, x10, x17
    b.ne .Lfc_sc_str_h
    add x0, x0, #8
    b .Lfc_sc_str
.Lfc_sc_str_h:
    neg x11, x10
    and x11, x10, x11               // lowest special byte's 0x80 bit
    rbit x10, x10
    clz x10, x10
    add x0, x0, x10, lsr #3
    add x0, x0, #1
    tst x11, x3                     // was it '"'?! ZERO MEMORY LOAD!
    b.ne .Lfc_sc
    ldrb w8, [x0, #-1]
    cbz w8, .Ljsv_err
    ldrb w8, [x0], #1               // skip escaped char
    cbz w8, .Ljsv_err
    b .Lfc_sc_str
.Lfc_sc_str_b:
    mov w13, #92
.Lfc_sc_str_bl:
    ldrb w8, [x0], #1
    cbz w8, .Ljsv_err
    cmp w8, w4
    ccmp w8, w13, #4, ne
    b.eq .Lfc_sc_str_bh
    tst x0, #4095
    b.ne .Lfc_sc_str_bl
    b .Lfc_sc_str
.Lfc_sc_str_bh:
    cmp w8, w4
    b.eq .Lfc_sc
    ldrb w8, [x0], #1
    cbz w8, .Ljsv_err
    b .Lfc_sc_str

.Ljsv_arr:
    add x0, x0, #1
    bl .Lj_skip_ws
    cmp x0, x1
    b.hs .Ljsv_err_pop
    ldrb w8, [x0]
    cmp w8, #93                     // ']'
    b.eq .Ljsv_close1
    add x3, x3, #1
.Ljsv_arr_l:
    stp x2, x3, [sp, #-16]!
    bl .Lj_skip_val
    ldp x2, x3, [sp], #16
    cbz x0, .Ljsv_err_pop
    bl .Lj_skip_ws
    cmp x0, x1
    b.hs .Ljsv_err_pop
    ldrb w8, [x0]
    cmp w8, #93
    b.eq .Ljsv_close1
    cmp w8, #44                     // ','
    b.ne .Ljsv_err_pop
    add x0, x0, #1
    b .Ljsv_arr_l

.Ljsv_obj:
    add x0, x0, #1
    bl .Lj_skip_ws
    cmp x0, x1
    b.hs .Ljsv_err_pop
    ldrb w8, [x0]
    cmp w8, #125                    // '}'
    b.eq .Ljsv_close1
    add x3, x3, #1
.Ljsv_obj_l:
    bl .Lj_skip_ws
    bl .Lj_skip_str                 // key string
    cbz x0, .Ljsv_err_pop
    bl .Lj_skip_ws
    cmp x0, x1
    b.hs .Ljsv_err_pop
    ldrb w8, [x0]
    cmp w8, #58                     // ':'
    b.ne .Ljsv_err_pop
    add x0, x0, #1
    stp x2, x3, [sp, #-16]!
    bl .Lj_skip_val
    ldp x2, x3, [sp], #16
    cbz x0, .Ljsv_err_pop
    bl .Lj_skip_ws
    cmp x0, x1
    b.hs .Ljsv_err_pop
    ldrb w8, [x0]
    cmp w8, #125
    b.eq .Ljsv_close1
    cmp w8, #44
    b.ne .Ljsv_err_pop
    add x0, x0, #1
    b .Ljsv_obj_l

.Ljsv_close1:
    add x0, x0, #1
.Ljsv_ok_pop:
    ldp x29, x30, [sp], #16
    ret
.Ljsv_err_pop:
    ldp x29, x30, [sp], #16
.Ljsv_err:
    mov x0, #0
    ret

// .Lj_key_eq_esc(x0=doc_start, x1=doc_end, x2=target_start, x3=target_end) -> x0=1 if equal else 0
// Decodes JSON string escapes in [doc_start..doc_end) on the fly while comparing to [target_start..target_end).
// Preserves x14..x17 and all callee-saved registers.
.Lj_key_eq_esc:
.Ljke_loop:
    cmp x0, x1
    b.hs .Ljke_end
    ldrb w8, [x0], #1
    cmp w8, #92                     // '\\'
    b.eq .Ljke_esc
    cmp x2, x3
    b.hs .Ljke_no
    ldrb w9, [x2], #1
    cmp w8, w9
    b.eq .Ljke_loop
.Ljke_no:
    mov x0, #0
    ret
.Ljke_end:
    cmp x2, x3
    cset x0, eq
    ret
.Ljke_esc:
    cmp x0, x1
    b.hs .Ljke_no
    ldrb w8, [x0], #1
    cmp w8, #34                     // '\"'
    b.eq .Ljke_cmp1
    cmp w8, #92                     // '\\'
    b.eq .Ljke_cmp1
    cmp w8, #47                     // '/'
    b.eq .Ljke_cmp1
    cmp w8, #110                    // 'n'
    b.ne 1f
    mov w8, #10
    b .Ljke_cmp1
1:  cmp w8, #114                    // 'r'
    b.ne 2f
    mov w8, #13
    b .Ljke_cmp1
2:  cmp w8, #116                    // 't'
    b.ne 3f
    mov w8, #9
    b .Ljke_cmp1
3:  cmp w8, #98                     // 'b'
    b.ne 4f
    mov w8, #8
    b .Ljke_cmp1
4:  cmp w8, #102                    // 'f'
    b.ne 5f
    mov w8, #12
    b .Ljke_cmp1
5:  cmp w8, #117                    // 'u'
    b.ne .Ljke_no
    add x7, x0, #4
    cmp x7, x1
    b.hi .Ljke_no
    mov w9, #0
    mov x10, #0
.Ljke_hex:
    ldrb w11, [x0, x10]
    sub w12, w11, #48
    cmp w12, #9
    b.ls .Ljke_hd
    orr w12, w11, #32
    sub w12, w12, #87
    cmp w12, #10
    b.lo .Ljke_no
    cmp w12, #15
    b.hi .Ljke_no
.Ljke_hd:
    lsl w9, w9, #4
    orr w9, w9, w12
    add x10, x10, #1
    cmp x10, #4
    b.lo .Ljke_hex
    add x0, x0, #4
    cbz w9, .Ljke_fffd
    lsr w10, w9, #10
    cmp w10, #0x36                  // high surrogate?
    b.eq .Ljke_hi_sur
    cmp w10, #0x37                  // lone low surrogate?
    b.eq .Ljke_fffd
    b .Ljke_enc
.Ljke_hi_sur:
    add x7, x0, #6
    cmp x7, x1
    b.hi .Ljke_fffd
    ldrb w11, [x0]
    cmp w11, #92
    b.ne .Ljke_fffd
    ldrb w11, [x0, #1]
    cmp w11, #117
    b.ne .Ljke_fffd
    mov w13, #0
    mov x10, #2
.Ljke_hex2:
    ldrb w11, [x0, x10]
    sub w12, w11, #48
    cmp w12, #9
    b.ls .Ljke_hd2
    orr w12, w11, #32
    sub w12, w12, #87
    cmp w12, #10
    b.lo .Ljke_fffd
    cmp w12, #15
    b.hi .Ljke_fffd
.Ljke_hd2:
    lsl w13, w13, #4
    orr w13, w13, w12
    add x10, x10, #1
    cmp x10, #6
    b.lo .Ljke_hex2
    lsr w10, w13, #10
    cmp w10, #0x37
    b.ne .Ljke_fffd
    add x0, x0, #6
    and w9, w9, #0x3FF
    and w13, w13, #0x3FF
    add w9, w13, w9, lsl #10
    add w9, w9, #0x10, lsl #12
    // Compare 4 UTF-8 bytes against [x2..x3)
    add x7, x2, #4
    cmp x7, x3
    b.hi .Ljke_no
    lsr w10, w9, #18
    orr w10, w10, #0xF0
    ldrb w11, [x2], #1
    cmp w10, w11
    b.ne .Ljke_no
    lsr w10, w9, #12
    and w10, w10, #0x3F
    orr w10, w10, #0x80
    ldrb w11, [x2], #1
    cmp w10, w11
    b.ne .Ljke_no
    lsr w10, w9, #6
    and w10, w10, #0x3F
    orr w10, w10, #0x80
    ldrb w11, [x2], #1
    cmp w10, w11
    b.ne .Ljke_no
    and w10, w9, #0x3F
    orr w10, w10, #0x80
    ldrb w11, [x2], #1
    cmp w10, w11
    b.ne .Ljke_no
    b .Ljke_loop
.Ljke_fffd:
    mov w9, #0xFFFD
.Ljke_enc:
    cmp w9, #0x80
    b.hs .Ljke_u2
    mov w8, w9
.Ljke_cmp1:
    cmp x2, x3
    b.hs .Ljke_no
    ldrb w11, [x2], #1
    cmp w8, w11
    b.eq .Ljke_loop
    b .Ljke_no
.Ljke_u2:
    cmp w9, #0x800
    b.hs .Ljke_u3
    add x7, x2, #2
    cmp x7, x3
    b.hi .Ljke_no
    lsr w10, w9, #6
    orr w10, w10, #0xC0
    ldrb w11, [x2], #1
    cmp w10, w11
    b.ne .Ljke_no
    and w10, w9, #0x3F
    orr w10, w10, #0x80
    ldrb w11, [x2], #1
    cmp w10, w11
    b.ne .Ljke_no
    b .Ljke_loop
.Ljke_u3:
    add x7, x2, #3
    cmp x7, x3
    b.hi .Ljke_no
    lsr w10, w9, #12
    orr w10, w10, #0xE0
    ldrb w11, [x2], #1
    cmp w10, w11
    b.ne .Ljke_no
    lsr w10, w9, #6
    and w10, w10, #0x3F
    orr w10, w10, #0x80
    ldrb w11, [x2], #1
    cmp w10, w11
    b.ne .Ljke_no
    and w10, w9, #0x3F
    orr w10, w10, #0x80
    ldrb w11, [x2], #1
    cmp w10, w11
    b.ne .Ljke_no
    b .Ljke_loop

// .Lj_find_key(x0=obj_p, x1=end, x2=key_ptr, x3=key_len) -> x0=val_start (or 0), x1=val_end
// Zero-alloc scan of top-level keys of JSON object [obj_p..end).
.Lj_find_key:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x1                     // end
    mov x20, x2                     // key_ptr
    mov x21, x3                     // key_len

    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljfk_no
    ldrb w8, [x0]
    cmp w8, #123                    // '{'
    b.ne .Ljfk_no
    add x0, x0, #1
.Ljfk_loop:
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljfk_no
    ldrb w8, [x0]
    cmp w8, #125                    // '}'
    b.eq .Ljfk_no
    cmp w8, #34                     // '"'
    b.ne .Ljfk_no
    add x22, x0, #1                 // key_start = after '"'
    mov x1, x19
    mov x2, #0
    bl .Lj_skip_str                 // x0 = after closing '"'
    cbz x0, .Ljfk_no
    sub x9, x0, #1                  // key_end (at closing '"')
    // Skip ws and ':'
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljfk_no
    ldrb w8, [x0]
    cmp w8, #58                     // ':'
    b.ne .Ljfk_no
    add x0, x0, #1
    mov x1, x19
    bl .Lj_skip_ws
    // Compare key bytes (decoding escapes in document key if present)
    stp x0, xzr, [sp, #-16]!
    mov x0, x22
    mov x1, x9
    mov x2, x20
    add x3, x20, x21
    bl .Lj_key_eq_esc
    mov x10, x0
    ldp x0, xzr, [sp], #16
    cbz x10, .Ljfk_skip
.Ljfk_hit:
    // Found! Find value end too
    mov x22, x0                     // val_start
    mov x1, x19
    mov x2, #0
    mov x3, #0
    bl .Lj_skip_val                 // x0 = val_end
    cbz x0, .Ljfk_no
    mov x1, x0                      // x1 = val_end
    mov x0, x22                     // x0 = val_start
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.Ljfk_skip:
    mov x1, x19
    mov x2, #0
    mov x3, #0
    bl .Lj_skip_val
    cbz x0, .Ljfk_no
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljfk_no
    ldrb w8, [x0]
    cmp w8, #44                     // ','
    b.ne .Ljfk_no
    add x0, x0, #1
    b .Ljfk_loop
.Ljfk_no:
    mov x0, #0
    mov x1, #0
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lj_unescape_str(x0=qstart, x1=qend, x2=alloc_fn) -> x0=new_str (or 0 if not string)
// qstart points at opening '"', qend points just past closing '"'
.Lj_unescape_str:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    sub x9, x1, x0
    cmp x9, #2
    b.lo .Lju_no
    ldrb w8, [x0]
    cmp w8, #34
    b.ne .Lju_no
    add x19, x0, #1                 // src = inside quotes
    sub x20, x1, #1                 // src_end = at closing '"'
    mov x21, x2                     // alloc_fn
    sub x22, x20, x19               // raw_len
    add x0, x22, #1
    blr x21
    mov w8, #92
    dup v29.16b, w8
    mov x4, x0                      // out_base
    mov x5, x0                      // dst
    mov x6, x19                     // cur
.Lju_loop:
    add x7, x6, #16
    cmp x7, x20
    b.hi .Lju_sc
    ldr q0, [x6]
    cmeq v1.16b, v0.16b, v29.16b    // any '\\'?
    shrn v1.8b, v1.8h, #4
    fmov x8, d1
    cbnz x8, .Lju_vec_hit
    str q0, [x5], #16
    add x6, x6, #16
    b .Lju_loop
.Lju_vec_hit:
    // Copy full 16B block (guaranteed to fit since output <= input and x6 + 16 <= x20),
    // advance directly to the first '\\', and decode the escape without re-testing the block!
    str q0, [x5]
    rbit x8, x8
    clz x8, x8
    lsr x8, x8, #2
    add x5, x5, x8
    add x6, x6, x8
    add x6, x6, #1
    b .Lju_esc
.Lju_sc:
    cmp x6, x20
    b.hs .Lju_done
    ldrb w8, [x6], #1
    cmp w8, #92                     // '\\'
    b.ne .Lju_put
.Lju_esc:
    cmp x6, x20
    b.hs .Lju_done
    ldrb w8, [x6], #1
    cmp w8, #110
    b.ne 1f
    mov w8, #10
    b .Lju_put // \n
1:  cmp w8, #114
    b.ne 2f
    mov w8, #13
    b .Lju_put // \r
2:  cmp w8, #116
    b.ne 3f
    mov w8, #9
    b .Lju_put // \t
3:  cmp w8, #98
    b.ne 4f
    mov w8, #8
    b .Lju_put // \b
4:  cmp w8, #102
    b.ne 5f
    mov w8, #12
    b .Lju_put // \f
5:  cmp w8, #117
    b.ne .Lju_put // \uXXXX
    add x7, x6, #4
    cmp x7, x20
    b.hi .Lju_no
    mov w9, #0
    mov x10, #0
.Lju_hex:
    ldrb w11, [x6, x10]
    sub w12, w11, #48
    cmp w12, #9
    b.ls .Lju_hd
    orr w12, w11, #32
    sub w12, w12, #87
    cmp w12, #10
    b.lo .Lju_no
    cmp w12, #15
    b.hi .Lju_no
.Lju_hd:
    lsl w9, w9, #4
    orr w9, w9, w12
    add x10, x10, #1
    cmp x10, #4
    b.lo .Lju_hex
    add x6, x6, #4
    // Map \u0000 to U+FFFD so NUL-terminated Luma str does not truncate trailing text (#368).
    cbz w9, .Lju_fffd
    // Handle UTF-16 surrogate pairs (\uD800..\uDBFF followed by \uDC00..\uDFFF) -> 4-byte UTF-8;
    // lone surrogates map to U+FFFD (EF BF BD) so output is always valid UTF-8.
    lsr w10, w9, #10
    cmp w10, #0x36                  // high surrogate 0xD800..0xDBFF?
    b.eq .Lju_hi_sur
    cmp w10, #0x37                  // lone low surrogate 0xDC00..0xDFFF?
    b.eq .Lju_fffd
    b .Lju_enc
.Lju_hi_sur:
    add x7, x6, #6
    cmp x7, x20
    b.hi .Lju_fffd
    ldrb w11, [x6]
    cmp w11, #92                    // '\\'
    b.ne .Lju_fffd
    ldrb w11, [x6, #1]
    cmp w11, #117                   // 'u'
    b.ne .Lju_fffd
    mov w13, #0
    mov x10, #2
.Lju_hex2:
    ldrb w11, [x6, x10]
    sub w12, w11, #48
    cmp w12, #9
    b.ls .Lju_hd2
    orr w12, w11, #32
    sub w12, w12, #87
    cmp w12, #10
    b.lo .Lju_fffd
    cmp w12, #15
    b.hi .Lju_fffd
.Lju_hd2:
    lsl w13, w13, #4
    orr w13, w13, w12
    add x10, x10, #1
    cmp x10, #6
    b.lo .Lju_hex2
    lsr w10, w13, #10
    cmp w10, #0x37                  // low surrogate 0xDC00..0xDFFF?
    b.ne .Lju_fffd
    add x6, x6, #6
    and w9, w9, #0x3FF
    and w13, w13, #0x3FF
    add w9, w13, w9, lsl #10
    add w9, w9, #0x10, lsl #12      // cp = 0x10000 + ((hi - 0xD800) << 10) + (lo - 0xDC00)
    lsr w10, w9, #18
    orr w10, w10, #0xF0
    strb w10, [x5], #1
    lsr w10, w9, #12
    and w10, w10, #0x3F
    orr w10, w10, #0x80
    strb w10, [x5], #1
    lsr w10, w9, #6
    and w10, w10, #0x3F
    orr w10, w10, #0x80
    strb w10, [x5], #1
    and w10, w9, #0x3F
    orr w10, w10, #0x80
    strb w10, [x5], #1
    b .Lju_loop
.Lju_fffd:
    mov w9, #0xFFFD
.Lju_enc:
    // Encode codepoint w9 as UTF-8 (1/2/3 bytes)
    cmp w9, #0x80
    b.hs .Lju_u2
    strb w9, [x5], #1
    b .Lju_loop
.Lju_u2:
    cmp w9, #0x800
    b.hs .Lju_u3
    lsr w10, w9, #6
    orr w10, w10, #0xC0
    strb w10, [x5], #1
    and w10, w9, #0x3F
    orr w10, w10, #0x80
    strb w10, [x5], #1
    b .Lju_loop
.Lju_u3:
    lsr w10, w9, #12
    orr w10, w10, #0xE0
    strb w10, [x5], #1
    lsr w10, w9, #6
    and w10, w10, #0x3F
    orr w10, w10, #0x80
    strb w10, [x5], #1
    and w10, w9, #0x3F
    orr w10, w10, #0x80
    strb w10, [x5], #1
    b .Lju_loop
.Lju_put:
    strb w8, [x5], #1
    b .Lju_loop
.Lju_done:
    strb wzr, [x5]
    mov x0, x4
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
.Lju_no:
    mov x0, #0
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lj_arr_elem(x0=arr_p, x1=end, x2=target_idx) -> x0=elem_start(or 0), x1=elem_end, x2=total_count(if target_idx<0)
.Lj_arr_elem:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x1                     // end
    mov x20, x2                     // target_idx (-1 => count only)
    mov x21, #0                     // idx = 0

    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljae_bad
    ldrb w8, [x0]
    cmp w8, #91                     // '['
    b.ne .Ljae_bad
    add x0, x0, #1
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljae_bad
    ldrb w8, [x0]
    cmp w8, #93                     // ']' empty array
    b.eq .Ljae_empty
.Ljae_loop:
    mov x1, x19
    bl .Lj_skip_ws
    mov x22, x0                     // elem_start
    mov x1, x19
    mov x2, #0
    mov x3, #0
    bl .Lj_skip_val                 // x0 = elem_end
    cbz x0, .Ljae_bad
    cmp x21, x20
    b.eq .Ljae_hit
    add x21, x21, #1
    mov x1, x19
    bl .Lj_skip_ws
    cmp x0, x19
    b.hs .Ljae_bad
    ldrb w8, [x0]
    cmp w8, #93
    b.eq .Ljae_end
    cmp w8, #44
    b.ne .Ljae_bad
    add x0, x0, #1
    b .Ljae_loop
.Ljae_hit:
    mov x1, x0
    mov x0, x22
    mov x2, x21
    b .Ljae_ret
.Ljae_empty:
.Ljae_end:
    mov x0, #0
    mov x1, #0
    mov x2, x21
    b .Ljae_ret
.Ljae_bad:
    mov x0, #0
    mov x1, #0
    mov x2, #-1
.Ljae_ret:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// Operation Implementations
// ============================================================================

// op 0: validate(s) -> bool (ZERO-STACK, ZERO-CALLEE-SAVE LEAF 8B GPR SWAR RFC-8259 validator!)
// Entry: x1 = s (x0 == 0). ZERO stack traffic, ZERO strlen, ZERO NEON->GP stalls, ZERO memory reload on quote hit!
// Registers: x0=cur, x1=bitstack(64b), x2=depth, x3=M01, x4=M20, x5=M22, x6=M5C, x7=M80, x16=orig_s, w14='"', w15='\\'
.Lj_op_validate_leaf:
    mov x0, x1                      // cur = s
    mov x16, x1                     // orig_s (for rare depth > 64 fallback)
    mov x1, #0                      // bitstack (bit 0 = innermost: 1=obj, 0=arr)
    mov x2, #0                      // depth = 0
    mov x3, #0x0101010101010101     // M01
    mov x4, #0x2020202020202020     // M20
    mov x5, #0x2222222222222222     // M22 ('"')
    movz x6, #0x5C5C
    movk x6, #0x5C5C, lsl #16
    movk x6, #0x5C5C, lsl #32
    movk x6, #0x5C5C, lsl #48       // M5C ('\\')
    mov x7, #0x8080808080808080     // M80
    mov w14, #34
    mov w15, #92

.Ljv_val:
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Ljv_vdisp
.Ljv_ws1:
    cmp w8, #32
    b.eq 1f
    cmp w8, #10
    b.eq 1f
    cmp w8, #13
    b.eq 1f
    cmp w8, #9
    b.ne .Ljv_vdisp
1:  ldrb w8, [x0, #1]!
    b .Ljv_ws1

.Ljv_vdisp:
    cmp w8, #34                     // '"' string
    b.eq .Ljv_str
    cmp w8, #123                    // '{' object
    b.eq .Ljv_obj_open
    cmp w8, #91                     // '[' array
    b.eq .Ljv_arr_open
    cmp w8, #116                    // 't'
    b.eq .Ljv_true
    cmp w8, #102                    // 'f'
    b.eq .Ljv_false
    cmp w8, #110                    // 'n'
    b.eq .Ljv_null
    // Number
    cmp w8, #45
    b.ne .Ljv_nd
    ldrb w8, [x0, #1]!
.Ljv_nd:
    cmp w8, #48
    b.eq .Ljv_nz
    sub w9, w8, #49
    cmp w9, #8
    b.hi .Ljv_fail
    add x0, x0, #1
.Ljv_ni:
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljv_nf
    add x0, x0, #1
    b .Ljv_ni
.Ljv_nz:
    ldrb w8, [x0, #1]!
.Ljv_nf:
    cmp w8, #46
    b.ne .Ljv_ne
    ldrb w8, [x0, #1]!
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljv_fail
    add x0, x0, #1
.Ljv_nfl:
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljv_ne
    add x0, x0, #1
    b .Ljv_nfl
.Ljv_ne:
    orr w9, w8, #32
    cmp w9, #101
    b.ne .Ljv_after
    ldrb w8, [x0, #1]!
    cmp w8, #43
    b.eq 2f
    cmp w8, #45
    b.ne 3f
2:  ldrb w8, [x0, #1]!
3:  sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljv_fail
    add x0, x0, #1
.Ljv_nel:
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljv_after
    add x0, x0, #1
    b .Ljv_nel

.Ljv_true:
    ldrb w8, [x0, #1]
    cmp w8, #114
    b.ne .Ljv_fail
    ldrb w8, [x0, #2]
    cmp w8, #117
    b.ne .Ljv_fail
    ldrb w8, [x0, #3]
    cmp w8, #101
    b.ne .Ljv_fail
    add x0, x0, #4
    b .Ljv_after
.Ljv_null:
    ldrb w8, [x0, #1]
    cmp w8, #117
    b.ne .Ljv_fail
    ldrb w8, [x0, #2]
    cmp w8, #108
    b.ne .Ljv_fail
    ldrb w8, [x0, #3]
    cmp w8, #108
    b.ne .Ljv_fail
    add x0, x0, #4
    b .Ljv_after
.Ljv_false:
    ldrb w8, [x0, #1]
    cmp w8, #97
    b.ne .Ljv_fail
    ldrb w8, [x0, #2]
    cmp w8, #108
    b.ne .Ljv_fail
    ldrb w8, [x0, #3]
    cmp w8, #115
    b.ne .Ljv_fail
    ldrb w8, [x0, #4]
    cmp w8, #101
    b.ne .Ljv_fail
    add x0, x0, #5
    b .Ljv_after

.Ljv_str:
    // Page-safe 8B GPR SWAR string skip — ZERO memory reload on closing '"' hit!
    add x0, x0, #1
.Ljv_s_swar:
    and x9, x0, #4095
    cmp x9, #4088
    b.hi .Ljv_ssc
    ldr x8, [x0]
    sub x9, x8, x4
    bic x9, x9, x8                  // < 0x20
    eor x10, x8, x5
    sub x11, x10, x3
    bic x11, x11, x10               // x11 = '"' mask
    eor x10, x8, x6
    sub x12, x10, x3
    bic x12, x12, x10               // == '\\'
    orr x9, x9, x11
    orr x9, x9, x12
    orr x9, x9, x8                  // also catch any non-ASCII byte (>= 0x80) for UTF-8 check
    ands x9, x9, x7
    b.ne .Ljv_s_hit
    add x0, x0, #8
    b .Ljv_s_swar
.Ljv_s_hit:
    neg x10, x9
    and x10, x9, x10                // lowest special byte's 0x80 bit
    rbit x9, x9
    clz x9, x9
    add x0, x0, x9, lsr #3
    add x0, x0, #1
    tst x10, x11                    // was lowest special byte '"'?! ZERO MEMORY LOAD!
    b.ne .Ljv_after
    tst x10, x12                    // was it '\\'?
    b.ne .Ljv_s_esc
    ldrb w8, [x0, #-1]
    cmp w8, #0x80
    b.lo .Ljv_fail                  // < 0x20 invalid!
    stp x29, x30, [sp, #-16]!
    bl .Lj_val_utf8_nul
    ldp x29, x30, [sp], #16
    cbz x0, .Ljv_fail
    b .Ljv_s_swar
.Ljv_s_esc:
    sub x0, x0, #1
    stp x29, x30, [sp, #-16]!
    bl .Lj_skip_str_esc_nul
    ldp x29, x30, [sp], #16
    cbz x0, .Ljv_fail
    b .Ljv_s_swar
.Ljv_ssc:
    ldrb w8, [x0], #1
    sub w9, w8, #32
    cmp w9, #95
    ccmp w8, w14, #4, ls
    ccmp w8, w15, #4, ne
    b.eq .Ljv_ssc_h
    tst x0, #4095
    b.ne .Ljv_ssc
    b .Ljv_s_swar
.Ljv_ssc_h:
    cmp w8, #34
    b.eq .Ljv_after
    cmp w8, #92
    b.eq .Ljv_s_esc
    cmp w8, #0x80
    b.lo .Ljv_fail
    stp x29, x30, [sp, #-16]!
    bl .Lj_val_utf8_nul
    ldp x29, x30, [sp], #16
    cbz x0, .Ljv_fail
    b .Ljv_s_swar

.Ljv_obj_open:
    ldrb w8, [x0, #1]!
    cmp w8, #32
    b.hi 4f
.Ljv_ws_oo:
    cmp w8, #32
    b.eq 41f
    cmp w8, #10
    b.eq 41f
    cmp w8, #13
    b.eq 41f
    cmp w8, #9
    b.ne 4f
41: ldrb w8, [x0, #1]!
    b .Ljv_ws_oo
4:  cmp w8, #125                    // empty {}
    b.eq .Ljv_empty_close
    cmp x2, #64
    b.hs .Ljv_fail_deep
    lsl x1, x1, #1
    orr x1, x1, #1                  // push 1 = object
    add x2, x2, #1
    b .Ljv_key

.Ljv_arr_open:
    ldrb w8, [x0, #1]!
    cmp w8, #32
    b.hi 5f
.Ljv_ws_ao:
    cmp w8, #32
    b.eq 51f
    cmp w8, #10
    b.eq 51f
    cmp w8, #13
    b.eq 51f
    cmp w8, #9
    b.ne 5f
51: ldrb w8, [x0, #1]!
    b .Ljv_ws_ao
5:  cmp w8, #93                     // empty []
    b.eq .Ljv_empty_close
    cmp x2, #64
    b.hs .Ljv_fail_deep
    lsl x1, x1, #1                  // push 0 = array
    add x2, x2, #1
    b .Ljv_val

.Ljv_empty_close:
    add x0, x0, #1
    b .Ljv_after

.Ljv_key:
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 6f
.Ljv_ws_k:
    cmp w8, #32
    b.eq 61f
    cmp w8, #10
    b.eq 61f
    cmp w8, #13
    b.eq 61f
    cmp w8, #9
    b.ne 6f
61: ldrb w8, [x0, #1]!
    b .Ljv_ws_k
6:  cmp w8, #34
    b.ne .Ljv_fail
    add x0, x0, #1
.Ljv_k_swar:
    and x9, x0, #4095
    cmp x9, #4088
    b.hi .Ljv_kloop
    ldr x8, [x0]
    sub x9, x8, x4
    bic x9, x9, x8                  // < 0x20
    eor x10, x8, x5
    sub x11, x10, x3
    bic x11, x11, x10               // x11 = '"' mask
    eor x10, x8, x6
    sub x12, x10, x3
    bic x12, x12, x10               // == '\\'
    orr x9, x9, x11
    orr x9, x9, x12
    orr x9, x9, x8                  // also catch any non-ASCII byte (>= 0x80) for UTF-8 check
    ands x9, x9, x7
    b.ne .Ljv_k_hit
    add x0, x0, #8
    b .Ljv_k_swar
.Ljv_k_hit:
    neg x10, x9
    and x10, x9, x10
    rbit x9, x9
    clz x9, x9
    add x0, x0, x9, lsr #3
    add x0, x0, #1
    tst x10, x11                    // was lowest special byte '"'?! ZERO MEMORY LOAD!
    b.ne .Ljv_kdone
    tst x10, x12
    b.ne .Ljv_k_esc
    ldrb w8, [x0, #-1]
    cmp w8, #0x80
    b.lo .Ljv_fail
    stp x29, x30, [sp, #-16]!
    bl .Lj_val_utf8_nul
    ldp x29, x30, [sp], #16
    cbz x0, .Ljv_fail
    b .Ljv_k_swar
.Ljv_k_esc:
    sub x0, x0, #1
    stp x29, x30, [sp, #-16]!
    bl .Lj_skip_str_esc_nul
    ldp x29, x30, [sp], #16
    cbz x0, .Ljv_fail
    b .Ljv_k_swar
.Ljv_kloop:
    ldrb w8, [x0], #1
    sub w9, w8, #32
    cmp w9, #95
    ccmp w8, w14, #4, ls
    ccmp w8, w15, #4, ne
    b.eq .Ljv_kloop_h
    tst x0, #4095
    b.ne .Ljv_kloop
    b .Ljv_k_swar
.Ljv_kloop_h:
    cmp w8, #34
    b.eq .Ljv_kdone
    cmp w8, #92
    b.eq .Ljv_k_esc
    cmp w8, #0x80
    b.lo .Ljv_fail
    stp x29, x30, [sp, #-16]!
    bl .Lj_val_utf8_nul
    ldp x29, x30, [sp], #16
    cbz x0, .Ljv_fail
    b .Ljv_k_swar
.Ljv_kdone:
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 7f
.Ljv_ws_kd:
    cmp w8, #32
    b.eq 71f
    cmp w8, #10
    b.eq 71f
    cmp w8, #13
    b.eq 71f
    cmp w8, #9
    b.ne 7f
71: ldrb w8, [x0, #1]!
    b .Ljv_ws_kd
7:  cmp w8, #58                     // ':'
    b.ne .Ljv_fail
    add x0, x0, #1
    b .Ljv_val

.Ljv_after:
    cbz x2, .Ljv_root_done
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 8f
.Ljv_ws_af:
    cmp w8, #32
    b.eq 81f
    cmp w8, #10
    b.eq 81f
    cmp w8, #13
    b.eq 81f
    cmp w8, #9
    b.ne 8f
81: ldrb w8, [x0, #1]!
    b .Ljv_ws_af
8:  tbnz x1, #0, .Ljv_after_obj
    // Array
    cmp w8, #44                     // ','
    b.eq .Ljv_arr_next
    cmp w8, #93                     // ']'
    b.ne .Ljv_fail
    lsr x1, x1, #1
    sub x2, x2, #1
    add x0, x0, #1
    b .Ljv_after
.Ljv_arr_next:
    add x0, x0, #1
    b .Ljv_val
.Ljv_after_obj:
    cmp w8, #44                     // ','
    b.eq .Ljv_obj_next
    cmp w8, #125                    // '}'
    b.ne .Ljv_fail
    lsr x1, x1, #1
    sub x2, x2, #1
    add x0, x0, #1
    b .Ljv_after
.Ljv_obj_next:
    add x0, x0, #1
    b .Ljv_key

.Ljv_root_done:
    ldrb w8, [x0]
    cbz w8, .Ljv_ok
.Ljv_ws_rd:
    cmp w8, #32
    b.eq 91f
    cmp w8, #10
    b.eq 91f
    cmp w8, #13
    b.eq 91f
    cmp w8, #9
    b.ne .Ljv_fail
91: ldrb w8, [x0, #1]!
    cbnz w8, .Ljv_ws_rd
.Ljv_ok:
    mov x0, #1
    ret
.Ljv_fail:
    mov x0, #0
    ret
.Ljv_fail_deep:
    // Depth > 64: delegate safely to stack-based validator (supports up to 128!)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    mov x19, x16
    mov x0, x19
    bl .Lj_strlen
    add x1, x19, x0
    mov x0, x19
    mov x2, #1
    mov x3, #0
    bl .Lj_skip_val
    cbz x0, 92f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
    cmp w8, #0
    cset x0, eq
    b 93f
92: mov x0, #0
93: ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

.Lj_skip_ws_nul:
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Lswn_r
    b.eq .Lswn_a
    cmp w8, #10
    b.eq .Lswn_a
    cmp w8, #13
    b.eq .Lswn_a
    cmp w8, #9
    b.ne .Lswn_r
.Lswn_a:
    add x0, x0, #1
    b .Lj_skip_ws_nul
.Lswn_r:
    ret

// NUL-safe strict escape validator: x0 points at '\\', returns x0 after escape sequence (or 0 on error)
.Lj_skip_str_esc_nul:
    ldrb w8, [x0, #1]!
    cbz w8, .Ljsen_bad
    cmp w8, #34
    b.eq .Ljsen_1
    cmp w8, #92
    b.eq .Ljsen_1
    cmp w8, #47
    b.eq .Ljsen_1
    cmp w8, #98
    b.eq .Ljsen_1
    cmp w8, #102
    b.eq .Ljsen_1
    cmp w8, #110
    b.eq .Ljsen_1
    cmp w8, #114
    b.eq .Ljsen_1
    cmp w8, #116
    b.eq .Ljsen_1
    cmp w8, #117
    b.ne .Ljsen_bad
    mov x10, #1
.Ljsen_uh:
    ldrb w8, [x0, x10]
    sub w11, w8, #48
    cmp w11, #9
    b.ls .Ljsen_uok
    orr w11, w8, #32
    sub w11, w11, #97
    cmp w11, #5
    b.hi .Ljsen_bad
.Ljsen_uok:
    add x10, x10, #1
    cmp x10, #5
    b.lo .Ljsen_uh
    add x0, x0, #5
    ret
.Ljsen_1:
    add x0, x0, #1
    ret
.Ljsen_bad:
    mov x0, #0
    ret

// NUL-safe strict UTF-8 sequence validator (RFC 3629):
// Entry: w8 = lead byte (>= 0x80), x0 = pointer to byte after lead byte.
// Returns: x0 = pointer after full UTF-8 sequence, or 0 on invalid sequence.
// Preserves x1..x7, x14..x17 and all callee-saved registers.
.Lj_val_utf8_nul:
    cmp w8, #0xC2
    b.lo .Ljvu_bad
    cmp w8, #0xE0
    b.lo .Ljvu_2
    cmp w8, #0xF0
    b.lo .Ljvu_3
    cmp w8, #0xF4
    b.hi .Ljvu_bad
    // 4-byte sequence (0xF0..0xF4)
    ldrb w9, [x0]
    cmp w8, #0xF0
    b.ne 1f
    sub w10, w9, #0x90
    cmp w10, #0x2F
    b.hi .Ljvu_bad
    b 3f
1:  cmp w8, #0xF4
    b.ne 2f
    sub w10, w9, #0x80
    cmp w10, #0x0F
    b.hi .Ljvu_bad
    b 3f
2:  sub w10, w9, #0x80
    cmp w10, #0x3F
    b.hi .Ljvu_bad
3:  ldrb w9, [x0, #1]
    sub w10, w9, #0x80
    cmp w10, #0x3F
    b.hi .Ljvu_bad
    ldrb w9, [x0, #2]
    sub w10, w9, #0x80
    cmp w10, #0x3F
    b.hi .Ljvu_bad
    add x0, x0, #3
    ret
.Ljvu_3:
    // 3-byte sequence (0xE0..0xEF)
    ldrb w9, [x0]
    cmp w8, #0xE0
    b.ne 4f
    sub w10, w9, #0xA0
    cmp w10, #0x1F
    b.hi .Ljvu_bad
    b 6f
4:  cmp w8, #0xED
    b.ne 5f
    sub w10, w9, #0x80
    cmp w10, #0x1F
    b.hi .Ljvu_bad
    b 6f
5:  sub w10, w9, #0x80
    cmp w10, #0x3F
    b.hi .Ljvu_bad
6:  ldrb w9, [x0, #1]
    sub w10, w9, #0x80
    cmp w10, #0x3F
    b.hi .Ljvu_bad
    add x0, x0, #2
    ret
.Ljvu_2:
    // 2-byte sequence (0xC2..0xDF)
    ldrb w9, [x0]
    sub w10, w9, #0x80
    cmp w10, #0x3F
    b.hi .Ljvu_bad
    add x0, x0, #1
    ret
.Ljvu_bad:
    mov x0, #0
    ret

// ============================================================================
// Stlen-free NUL-safe fast paths for op 1 (has), op 2 (getStr), op 3 (getInt), op 7 (getPath)
// Eliminates redundant strlen(doc) scan on EVERY call!
// ============================================================================

// .Lj_find_key_nul(x0=obj_p, x2=key_ptr, x3=key_len) -> x0=val_start (or 0)
// Pins SWAR constants x14..x17 ONCE across all skipped keys, strings, and nested containers!
.Lj_find_key_nul:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x19, x20, [sp, #-16]!
    stp x21, x22, [sp, #-16]!
    mov x19, x2                     // key_ptr
    mov x20, x3                     // key_len
    mov w21, #0
    cbz x20, 0f
    ldrb w21, [x19]                 // w21 = key[0] pinned for 1-cycle reject!
0:  mov x14, #0x0101010101010101    // M01
    mov x15, #0x2222222222222222    // M22 ('"')
    movz x16, #0x5C5C
    movk x16, #0x5C5C, lsl #16
    movk x16, #0x5C5C, lsl #32
    movk x16, #0x5C5C, lsl #48      // M5C ('\\')
    mov x17, #0x8080808080808080    // M80
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
    cmp w8, #123                    // '{'
    b.ne .Ljfn_no
    add x0, x0, #1
.Ljfn_loop:
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 1f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
1:  cmp w8, #34                     // '"'
    b.ne .Ljfn_no
    add x22, x0, #1                 // key_start
    mov w2, #0                      // has_esc = 0
    mov x5, #0
    cbz x20, .Ljfn_cend
    ldrb w6, [x22]
    cmp w6, w21                     // fast byte-0 mismatch!
    b.ne .Ljfn_skip_k0
    cmp w6, #92                     // doc key starts with '\\'?
    b.eq .Ljfn_skip_k0_esc
    mov x5, #1                      // i = 1
.Ljfn_cmp:
    cmp x5, x20
    b.hs .Ljfn_cend
    ldrb w6, [x22, x5]
    ldrb w7, [x19, x5]
    cmp w6, w7
    b.ne .Ljfn_skip_k
    cmp w6, #92                     // doc key contains '\\'?
    b.eq .Ljfn_skip_k_esc
    add x5, x5, #1
    b .Ljfn_cmp
.Ljfn_cend:
    ldrb w6, [x22, x20]
    cmp w6, #34                     // closing '"' right after key?
    b.ne .Ljfn_skip_k
    add x0, x22, x20
    add x0, x0, #1
.Ljfn_matched:
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 2f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
2:  cmp w8, #58                     // ':'
    b.ne .Ljfn_no
    add x0, x0, #1
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Ljfn_done
    bl .Lj_skip_ws_nul
    b .Ljfn_done
.Ljfn_skip_k0_esc:
    mov w2, #1
.Ljfn_skip_k0:
    mov x0, x22
    b .Ljfn_sk_swar
.Ljfn_skip_k_esc:
    mov w2, #1
.Ljfn_skip_k:
    add x0, x22, x5                 // skip remaining key bytes
.Ljfn_sk_swar:
    and x10, x0, #4095
    cmp x10, #4088
    b.hi .Ljfn_skl_init
    ldr x8, [x0]
    sub x10, x8, x14
    bic x10, x10, x8                // == 0x00
    eor x11, x8, x15
    sub x3, x11, x14
    bic x3, x3, x11                 // x3 = '"' mask
    orr x10, x10, x3
    eor x11, x8, x16
    sub x13, x11, x14
    bic x13, x13, x11               // == '\\'
    orr x10, x10, x13
    ands x10, x10, x17
    b.ne .Ljfn_sk_hit
    add x0, x0, #8
    b .Ljfn_sk_swar
.Ljfn_sk_hit:
    neg x11, x10
    and x11, x10, x11
    rbit x10, x10
    clz x10, x10
    add x0, x0, x10, lsr #3
    add x0, x0, #1
    tst x11, x3                     // was it '"'?! ZERO MEMORY LOAD!
    b.ne .Ljfn_sk_end
    ldrb w8, [x0, #-1]
    cbz w8, .Ljfn_no
    mov w2, #1
    ldrb w8, [x0], #1
    cbz w8, .Ljfn_no
    b .Ljfn_sk_swar
.Ljfn_skl_init:
    mov w4, #34
    mov w5, #92
.Ljfn_skl:
    ldrb w8, [x0], #1
    cbz w8, .Ljfn_no
    cmp w8, w4
    ccmp w8, w5, #4, ne
    b.eq .Ljfn_skl_h
    tst x0, #4095
    b.ne .Ljfn_skl
    b .Ljfn_sk_swar
.Ljfn_skl_h:
    cmp w8, #34
    b.eq .Ljfn_sk_end
    mov w2, #1
    ldrb w8, [x0], #1
    cbz w8, .Ljfn_no
    b .Ljfn_sk_swar
.Ljfn_sk_end:
    cbz w2, .Ljfn_sk_col
    // Document key contained escape(s): decode-compare [x22 .. x0-1) against target [x19 .. x19+x20)
    stp x0, xzr, [sp, #-16]!
    sub x1, x0, #1
    mov x0, x22
    mov x2, x19
    add x3, x19, x20
    bl .Lj_key_eq_esc
    mov x9, x0
    ldp x0, xzr, [sp], #16
    cbnz x9, .Ljfn_matched
.Ljfn_sk_col:
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 3f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
3:  cmp w8, #58                     // ':'
    b.ne .Ljfn_no
    add x0, x0, #1
    bl .Lj_skip_val_nul_pinned
    cbz x0, .Ljfn_no
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 4f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
4:  cmp w8, #44                     // ','
    b.ne .Ljfn_no
    add x0, x0, #1
    b .Ljfn_loop
.Ljfn_no:
    mov x0, #0
.Ljfn_done:
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret

// .Lj_skip_val_nul(x0=p) -> x0=after_val (loads SWAR x14..x17; _pinned reuses them!)
.Lj_skip_val_nul:
    mov x14, #0x0101010101010101
    mov x15, #0x2222222222222222
    movz x16, #0x5C5C
    movk x16, #0x5C5C, lsl #16
    movk x16, #0x5C5C, lsl #32
    movk x16, #0x5C5C, lsl #48
    mov x17, #0x8080808080808080
.Lj_skip_val_nul_pinned:
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Lsvn_d
.Lsvn_w:
    cmp w8, #32
    b.eq 1f
    cmp w8, #10
    b.eq 1f
    cmp w8, #13
    b.eq 1f
    cmp w8, #9
    b.ne .Lsvn_d
1:  ldrb w8, [x0, #1]!
    b .Lsvn_w
.Lsvn_d:
    cbz w8, .Lsvn_err
    cmp w8, #34                     // '"'
    b.eq .Lsvn_str
    cmp w8, #123                    // '{'
    b.eq .Ljsv_fc_pinned
    cmp w8, #91                     // '['
    b.eq .Ljsv_fc_pinned
    // scalar token (number / true / false / null): advance until delimiter (',' '}' ']' ws '\0')
    add x0, x0, #1
    mov w12, #125
    mov w13, #93
.Lsvn_tok:
    ldrb w8, [x0]
    cmp w8, #32
    b.ls .Lsvn_ok
    cmp w8, #44
    ccmp w8, w12, #4, ne
    ccmp w8, w13, #4, ne
    b.eq .Lsvn_ok
    add x0, x0, #1
    b .Lsvn_tok
.Lsvn_str:
    add x0, x0, #1
.Lsvn_sw:
    and x10, x0, #4095
    cmp x10, #4088
    b.hi .Lsvn_sl_i
    ldr x8, [x0]
    sub x10, x8, x14
    bic x10, x10, x8
    eor x11, x8, x15
    sub x3, x11, x14
    bic x3, x3, x11                 // x3 = '"' mask
    orr x10, x10, x3
    eor x11, x8, x16
    sub x13, x11, x14
    bic x13, x13, x11
    orr x10, x10, x13
    ands x10, x10, x17
    b.ne .Lsvn_swh
    add x0, x0, #8
    b .Lsvn_sw
.Lsvn_swh:
    neg x11, x10
    and x11, x10, x11
    rbit x10, x10
    clz x10, x10
    add x0, x0, x10, lsr #3
    add x0, x0, #1
    tst x11, x3                     // was it '"'?! ZERO MEMORY LOAD!
    b.ne .Lsvn_ok
    ldrb w8, [x0, #-1]
    cbz w8, .Lsvn_err
    ldrb w8, [x0], #1
    cbz w8, .Lsvn_err
    b .Lsvn_sw
.Lsvn_sl_i:
    mov w4, #34
    mov w5, #92
.Lsvn_sl:
    ldrb w8, [x0], #1
    cbz w8, .Lsvn_err
    cmp w8, w4
    ccmp w8, w5, #4, ne
    b.eq .Lsvn_sl_h
    tst x0, #4095
    b.ne .Lsvn_sl
    b .Lsvn_sw
.Lsvn_sl_h:
    cmp w8, #34
    b.eq .Lsvn_ok
    ldrb w8, [x0], #1
    cbz w8, .Lsvn_err
    b .Lsvn_sw
.Lsvn_ok:
    ret
.Lsvn_err:
    mov x0, #0
    ret

// op 1: has(s, key) -> bool (strlen-free!)
.Lj_op_has:
    mov x0, x21
    bl .Lj_strlen
    mov x3, x0
    mov x0, x20
    mov x2, x21
    bl .Lj_find_key_nul
    cmp x0, #0
    cset x0, ne
    b .Lj_exit

// op 2: getStr(s, key, out_opt) -> out_opt (str?) (strlen-free!)
.Lj_op_getstr:
    str xzr, [x23]
    str xzr, [x23, #8]
    mov x0, x21
    bl .Lj_strlen
    mov x3, x0
    mov x0, x20
    mov x2, x21
    bl .Lj_find_key_nul
    cbz x0, .Lj_ret_opt
    ldrb w8, [x0]
    cmp w8, #34
    b.ne .Lj_ret_opt
    add x19, x0, #1                 // src_start
    mov x4, x19
    mov x5, #0                      // has_esc
    mov w14, #34
    mov w15, #92
.Ljgs_sc:
    ldrb w8, [x4], #1
    cbz w8, .Lj_ret_opt
    cmp w8, w14
    ccmp w8, w15, #4, ne
    b.ne .Ljgs_sc
    cmp w8, #34
    b.eq .Ljgs_f
    mov x5, #1
    ldrb w8, [x4], #1
    cbz w8, .Lj_ret_opt
    b .Ljgs_sc
.Ljgs_f:
    cbnz x5, .Ljgs_esc
    sub x4, x4, #1                  // at closing '"'
    sub x22, x4, x19                // len
    add x0, x22, #1
    blr x24
    mov x25, x0
    mov x1, x19
    mov x2, x22
    bl .Lj_memcpy
    strb wzr, [x25, x22]
    mov x1, #1
    str x1, [x23]
    str x25, [x23, #8]
    b .Lj_ret_opt
.Ljgs_esc:
    sub x0, x19, #1
    mov x1, x4
    mov x2, x24
    bl .Lj_unescape_str
    cbz x0, .Lj_ret_opt
    mov x1, #1
    str x1, [x23]
    str x0, [x23, #8]
    b .Lj_ret_opt

// op 3: getInt(s, key, out_opt) -> out_opt (i64?) (strlen-free!)
.Lj_op_getint:
    str xzr, [x23]
    str xzr, [x23, #8]
    mov x0, x21
    bl .Lj_strlen
    mov x3, x0
    mov x0, x20
    mov x2, x21
    bl .Lj_find_key_nul
    cbz x0, .Lj_ret_opt
    // Parse exact signed decimal integer directly from val_start up to delimiter
    mov x4, #0                      // neg
    ldrb w8, [x0]
    cmp w8, #45
    b.ne .Ljgi_d0
    mov x4, #1
    add x0, x0, #1
.Ljgi_d0:
    ldrb w8, [x0], #1
    sub w8, w8, #48
    cmp w8, #9
    b.hi .Lj_ret_opt                // must start with digit
    mov x5, x8                      // acc
    mov x6, #10
    mov x7, #0x7FFFFFFFFFFFFFFF
    add x7, x7, x4                  // max magnitude: INT64_MAX (pos) or 2^63 (neg)
.Ljgi_loop:
    ldrb w8, [x0], #1
    cbz w8, .Ljgi_ok
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Ljgi_delim
    umulh x10, x5, x6
    cbnz x10, .Lj_ret_opt
    mul x5, x5, x6
    adds x5, x5, x9
    b.cs .Lj_ret_opt
    cmp x5, x7
    b.hi .Lj_ret_opt
    b .Ljgi_loop
.Ljgi_delim:
    cmp w8, #46                     // '.' -> float, not int!
    b.eq .Lj_ret_opt
    orr w9, w8, #32
    cmp w9, #101                    // 'e'/'E' -> float, not int!
    b.eq .Lj_ret_opt
.Ljgi_ok:
    cbz x4, 1f
    neg x5, x5
1:  mov x1, #1
    str x1, [x23]
    str x5, [x23, #8]
    b .Lj_ret_opt

// op 4: getFloat(s, key, out_opt) -> out_opt (f64?)
.Lj_op_getfloat:
    str xzr, [x23]
    str xzr, [x23, #8]
    mov x0, x21
    bl .Lj_strlen
    mov x3, x0
    mov x0, x20
    mov x1, x26
    mov x2, x21
    bl .Lj_find_key
    cbz x0, .Lj_ret_opt
    // Parse JSON number [x0..x1) -> f64 bits in x5
    mov x4, #0                      // neg
    ldrb w8, [x0]
    cmp w8, #45
    b.ne .Ljgf_d0
    mov x4, #1
    add x0, x0, #1
    cmp x0, x1
    b.hs .Lj_ret_opt
.Ljgf_d0:
    ldrb w8, [x0]
    sub w9, w8, #48
    cmp w9, #9
    b.hi .Lj_ret_opt
    mov x5, #0                      // mantissa (up to 18 digits)
    mov x6, #0                      // sig_digits
    mov x7, #0                      // exp10
    mov x9, #0                      // in_frac
.Ljgf_loop:
    cmp x0, x1
    b.hs .Ljgf_scale
    ldrb w8, [x0]
    cmp w8, #46                     // '.'
    b.ne .Ljgf_ce
    cbnz x9, .Lj_ret_opt
    mov x9, #1
    add x0, x0, #1
    b .Ljgf_loop
.Ljgf_ce:
    orr w10, w8, #32
    cmp w10, #101                   // 'e'/'E'
    b.eq .Ljgf_exp
    sub w8, w8, #48
    cmp w8, #9
    b.hi .Lj_ret_opt
    add x0, x0, #1
    cmp x6, #18
    b.hs .Ljgf_extra
    mov x11, #10
    mul x5, x5, x11
    add x5, x5, x8
    add x6, x6, #1
    cbz x9, .Ljgf_loop
    sub x7, x7, #1
    b .Ljgf_loop
.Ljgf_extra:
    cbnz x9, .Ljgf_loop
    add x7, x7, #1
    b .Ljgf_loop
.Ljgf_exp:
    add x0, x0, #1
    cmp x0, x1
    b.hs .Lj_ret_opt
    mov x10, #0                     // eneg
    ldrb w8, [x0]
    cmp w8, #43
    b.eq .Ljgf_es
    cmp w8, #45
    b.ne .Ljgf_ed
    mov x10, #1
.Ljgf_es:
    add x0, x0, #1
.Ljgf_ed:
    mov x11, #0                     // eval
.Ljgf_el:
    cmp x0, x1
    b.hs .Ljgf_ea
    ldrb w8, [x0], #1
    sub w8, w8, #48
    cmp w8, #9
    b.hi .Lj_ret_opt
    mov x12, #10
    mul x11, x11, x12
    add x11, x11, x8
    b .Ljgf_el
.Ljgf_ea:
    cbz x10, 1f
    sub x7, x7, x11
    b .Ljgf_scale
1:  add x7, x7, x11
.Ljgf_scale:
    ucvtf d0, x5
    cbz x7, .Ljgf_sign
    fmov d2, #10.0
    cmp x7, #0
    b.lt .Ljgf_neg_e
.Ljgf_pos_l:
    fmul d0, d0, d2
    subs x7, x7, #1
    b.ne .Ljgf_pos_l
    b .Ljgf_sign
.Ljgf_neg_e:
    neg x7, x7
.Ljgf_neg_l:
    fdiv d0, d0, d2
    subs x7, x7, #1
    b.ne .Ljgf_neg_l
.Ljgf_sign:
    cbz x4, 2f
    fneg d0, d0
2:  fmov x5, d0
    mov x1, #1
    str x1, [x23]
    str x5, [x23, #8]
    b .Lj_ret_opt

// op 5: getBool(s, key, out_opt) -> out_opt (bool?)
.Lj_op_getbool:
    str xzr, [x23]
    str xzr, [x23, #8]
    mov x0, x21
    bl .Lj_strlen
    mov x3, x0
    mov x0, x20
    mov x1, x26
    mov x2, x21
    bl .Lj_find_key
    cbz x0, .Lj_ret_opt
    sub x2, x1, x0
    cmp x2, #4
    b.ne .Ljgb_f
    ldrb w8, [x0]
    cmp w8, #116                    // 't'
    b.ne .Lj_ret_opt
    mov x3, #1
    mov x4, #1
    str x3, [x23]
    str x4, [x23, #8]
    b .Lj_ret_opt
.Ljgb_f:
    cmp x2, #5
    b.ne .Lj_ret_opt
    ldrb w8, [x0]
    cmp w8, #102                    // 'f'
    b.ne .Lj_ret_opt
    mov x3, #1
    str x3, [x23]
    str xzr, [x23, #8]
    b .Lj_ret_opt

// op 6: getRaw(s, key, out_opt) -> out_opt (str?)
.Lj_op_getraw:
    str xzr, [x23]
    str xzr, [x23, #8]
    mov x0, x21
    bl .Lj_strlen
    mov x3, x0
    mov x0, x20
    mov x1, x26
    mov x2, x21
    bl .Lj_find_key
    cbz x0, .Lj_ret_opt
.Lj_copy_slice_opt:
    // x0=start, x1=end -> copy slice into alloc_fn and store in out_opt
    mov x27, x0
    sub x28, x1, x0
    add x0, x28, #1
    blr x24
    mov x19, x0
    mov x1, x27
    mov x2, x28
    bl .Lj_memcpy
    strb wzr, [x19, x28]
    mov x1, #1
    str x1, [x23]
    str x19, [x23, #8]
    b .Lj_ret_opt

// op 7: getPath(s, path, out_opt) -> out_opt (str?)
// Completely strlen-free on doc AND path! Zero redundant scans!
.Lj_op_getpath:
    str xzr, [x23]
    str xzr, [x23, #8]
    mov x27, x20                    // cur_start
    mov x19, x21                    // path_cur
.Ljgp_seg:
    ldrb w8, [x19]
    cbz w8, .Ljgp_leaf
    // Find next '.' or '\0'
    mov x4, x19
.Ljgp_dot:
    ldrb w8, [x4]
    cbz w8, .Ljgp_have
    cmp w8, #46                     // '.'
    b.eq .Ljgp_have
    add x4, x4, #1
    b .Ljgp_dot
.Ljgp_have:
    sub x5, x4, x19                 // seg_len
    cbz x5, .Lj_ret_opt
    mov x25, x4                     // x25 = next_path_cur (callee-saved!)
    cbz w8, 1f
    add x25, x25, #1
1:  mov x0, x27
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 2f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
2:  cmp w8, #123                    // '{' -> object key lookup
    b.eq .Ljgp_obj
    cmp w8, #91                     // '[' -> parse integer index
    b.ne .Lj_ret_opt
    mov x26, #0                     // x26 = target idx (callee-saved!)
    mov x9, #0
    mov x11, #10
    mov x12, #0x7FFFFFFFFFFFFFFF
.Ljgp_pidx:
    cmp x9, x5
    b.hs .Ljgp_aidx
    ldrb w10, [x19, x9]
    sub w10, w10, #48
    cmp w10, #9
    b.hi .Lj_ret_opt
    umulh x13, x26, x11
    cbnz x13, .Lj_ret_opt
    mul x26, x26, x11
    adds x26, x26, x10
    b.cs .Lj_ret_opt
    cmp x26, x12
    b.hi .Lj_ret_opt
    add x9, x9, #1
    b .Ljgp_pidx
.Ljgp_aidx:
    // Inline NUL-safe array element lookup (idx = x26, cur = x28)
    add x0, x0, #1
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 3f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
3:  cmp w8, #93                     // ']'
    b.eq .Lj_ret_opt
    mov x28, #0
.Ljgp_al:
    cmp x28, x26
    b.eq .Ljgp_ah
    bl .Lj_skip_val_nul
    cbz x0, .Lj_ret_opt
    add x28, x28, #1
    ldrb w8, [x0]
    cmp w8, #32
    b.hi 4f
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
4:  cmp w8, #44                     // ','
    b.ne .Lj_ret_opt
    add x0, x0, #1
    ldrb w8, [x0]
    cmp w8, #32
    b.hi .Ljgp_al
    bl .Lj_skip_ws_nul
    b .Ljgp_al
.Ljgp_ah:
    mov x27, x0
    mov x19, x25
    b .Ljgp_seg
.Ljgp_obj:
    mov x2, x19
    mov x3, x5
    mov x19, x25
    bl .Lj_find_key_nul
    cbz x0, .Lj_ret_opt
    mov x27, x0
    b .Ljgp_seg
.Ljgp_leaf:
    mov x0, x27
    bl .Lj_skip_ws_nul
    ldrb w8, [x0]
    cbz w8, .Lj_ret_opt
    cmp w8, #34
    b.ne .Ljgp_raw
    add x19, x0, #1
    mov x4, x19
    mov x5, #0
    mov w14, #34
    mov w15, #92
.Ljgpl_sc:
    ldrb w8, [x4], #1
    cbz w8, .Lj_ret_opt
    cmp w8, w14
    ccmp w8, w15, #4, ne
    b.ne .Ljgpl_sc
    cmp w8, #34
    b.eq .Ljgpl_f
    mov x5, #1
    ldrb w8, [x4], #1
    cbz w8, .Lj_ret_opt
    b .Ljgpl_sc
.Ljgpl_f:
    cbnz x5, .Ljgpl_esc
    sub x4, x4, #1
    sub x22, x4, x19
    add x0, x22, #1
    blr x24
    mov x25, x0
    mov x1, x19
    mov x2, x22
    bl .Lj_memcpy
    strb wzr, [x25, x22]
    mov x1, #1
    str x1, [x23]
    str x25, [x23, #8]
    b .Lj_ret_opt
.Ljgpl_esc:
    sub x0, x19, #1
    mov x1, x4
    mov x2, x24
    bl .Lj_unescape_str
    cbz x0, .Lj_ret_opt
    mov x1, #1
    str x1, [x23]
    str x0, [x23, #8]
    b .Lj_ret_opt
.Ljgp_raw:
    mov x27, x0
    bl .Lj_skip_val_nul
    cbz x0, .Lj_ret_opt
    mov x1, x0
    mov x0, x27
    b .Lj_copy_slice_opt

// op 8: arrayLen(s) -> i64
.Lj_op_arrlen:
    mov x0, x20
    mov x1, x26
    mov x2, #-1
    bl .Lj_arr_elem
    mov x0, x2
    b .Lj_exit

// op 9: arrayGet(s, idx, out_opt) -> out_opt (str?)
.Lj_op_arrget:
    str xzr, [x23]
    str xzr, [x23, #8]
    cmp x21, #0
    b.lt .Lj_ret_opt
    mov x0, x20
    mov x1, x26
    mov x2, x21
    bl .Lj_arr_elem
    cbz x0, .Lj_ret_opt
    b .Lj_copy_slice_opt

// op 10: stringifyStr(s) -> str ("..." with SIMD fast path when no escaping needed!)
.Lj_op_stringify:
    // Load NEON constants for Pass 1 (not read after allocator call blr x24)
    mov w8, #34
    dup v28.16b, w8
    mov w8, #92
    dup v29.16b, w8
    mov w8, #32
    dup v30.16b, w8
    // Worst-case size = slen * 2 + 3 (if only single-char escapes) or slen * 6 + 3 (for \u00XX)
    // Pass 1: count extra bytes needed using 16B NEON!
    mov x0, x20
    mov x1, #0                      // extra
.Ljss_cnt:
    add x2, x0, #16
    cmp x2, x26
    b.hi .Ljss_cnt_sc
    ldr q0, [x0]
    cmeq v1.16b, v0.16b, v28.16b
    cmeq v2.16b, v0.16b, v29.16b
    cmhi v3.16b, v30.16b, v0.16b
    orr v1.16b, v1.16b, v2.16b
    orr v1.16b, v1.16b, v3.16b
    shrn v1.8b, v1.8h, #4
    fmov x3, d1
    cbnz x3, .Ljss_cnt_sc16
    add x0, x0, #16
    b .Ljss_cnt
.Ljss_cnt_sc16:
    mov x4, #16
.Ljss_c16l:
    ldrb w8, [x0], #1
    cmp w8, #34
    b.eq 1f
    cmp w8, #92
    b.eq 1f
    cmp w8, #32
    b.hs 2f
    cmp w8, #10
    b.eq 1f
    cmp w8, #13
    b.eq 1f
    cmp w8, #9
    b.eq 1f
    cmp w8, #8
    b.eq 1f
    cmp w8, #12
    b.eq 1f
    add x1, x1, #5
    b 2f
1:  add x1, x1, #1
2:  subs x4, x4, #1
    b.ne .Ljss_c16l
    b .Ljss_cnt
.Ljss_cnt_sc:
    cmp x0, x26
    b.hs .Ljss_alloc
    ldrb w8, [x0], #1
    cmp w8, #34
    b.eq 3f
    cmp w8, #92
    b.eq 3f
    cmp w8, #32
    b.hs .Ljss_cnt_sc
    cmp w8, #10
    b.eq 3f
    cmp w8, #13
    b.eq 3f
    cmp w8, #9
    b.eq 3f
    cmp w8, #8
    b.eq 3f
    cmp w8, #12
    b.eq 3f
    add x1, x1, #5
    b .Ljss_cnt_sc
3:  add x1, x1, #1
    b .Ljss_cnt_sc

.Ljss_alloc:
    add x27, x25, x1
    add x27, x27, #2                // quoted len
    add x0, x27, #1
    blr x24
    mov x28, x0                     // out_base
    mov w8, #34
    strb w8, [x0], #1
    cbnz x1, .Ljss_esc_emit
    // Zero-escape fast path: direct 16B NEON copy!
    mov x1, x20
    mov x2, x25
    bl .Lj_memcpy
    add x0, x28, x25
    add x0, x0, #1
    mov w8, #34
    strb w8, [x0], #1
    strb wzr, [x0]
    mov x0, x28
    b .Lj_exit

.Ljss_esc_emit:
    mov x2, x20
.Ljss_el:
    cmp x2, x26
    b.hs .Ljss_edone
    ldrb w8, [x2], #1
    cmp w8, #34
    b.eq .Lje_q
    cmp w8, #92
    b.eq .Lje_bs
    cmp w8, #32
    b.hs .Lje_raw
    cmp w8, #10
    b.eq .Lje_n
    cmp w8, #13
    b.eq .Lje_r
    cmp w8, #9
    b.eq .Lje_t
    cmp w8, #8
    b.eq .Lje_b
    cmp w8, #12
    b.eq .Lje_f
    // \u00XX
    mov w9, #92
    strb w9, [x0], #1
    mov w9, #117
    strb w9, [x0], #1
    mov w9, #48
    strb w9, [x0], #1
    strb w9, [x0], #1
    lsr w9, w8, #4
    add w9, w9, #48
    cmp w9, #57
    b.ls 4f
    add w9, w9, #39
4:  strb w9, [x0], #1
    and w9, w8, #15
    add w9, w9, #48
    cmp w9, #57
    b.ls 5f
    add w9, w9, #39
5:  strb w9, [x0], #1
    b .Ljss_el
    .Lje_q:  mov w9, #92
    strb w9, [x0], #1
    mov w8, #34
    b .Lje_raw
    .Lje_bs: mov w9, #92
    strb w9, [x0], #1
    mov w8, #92
    b .Lje_raw
    .Lje_n:  mov w9, #92
    strb w9, [x0], #1
    mov w8, #110
    b .Lje_raw
    .Lje_r:  mov w9, #92
    strb w9, [x0], #1
    mov w8, #114
    b .Lje_raw
    .Lje_t:  mov w9, #92
    strb w9, [x0], #1
    mov w8, #116
    b .Lje_raw
    .Lje_b:  mov w9, #92
    strb w9, [x0], #1
    mov w8, #98
    b .Lje_raw
    .Lje_f:  mov w9, #92
    strb w9, [x0], #1
    mov w8, #102
.Lje_raw:
    strb w8, [x0], #1
    b .Ljss_el
.Ljss_edone:
    mov w8, #34
    strb w8, [x0], #1
    strb wzr, [x0]
    mov x0, x28
    b .Lj_exit

// op 11: minify(s) -> str (strips all out-of-string whitespace with NEON string copy!)
.Lj_op_minify:
    add x0, x25, #1
    blr x24
    // Load NEON constants AFTER blr x24 so callee-clobbered v28/v29 are safe on UEFI/Windows (#618)
    mov w8, #34
    dup v28.16b, w8
    mov w8, #92
    dup v29.16b, w8
    mov x28, x0                     // out_base
    mov x1, x0                      // dst
    mov x0, x20                     // src
.Ljm_loop:
    cmp x0, x26
    b.hs .Ljm_done
    ldrb w8, [x0]
    cmp w8, #32
    b.eq .Ljm_skip
    cmp w8, #10
    b.eq .Ljm_skip
    cmp w8, #13
    b.eq .Ljm_skip
    cmp w8, #9
    b.eq .Ljm_skip
    cmp w8, #34
    b.eq .Ljm_str
    strb w8, [x1], #1
    add x0, x0, #1
    b .Ljm_loop
.Ljm_skip:
    add x0, x0, #1
    b .Ljm_loop
.Ljm_str:
    strb w8, [x1], #1
    add x0, x0, #1
.Ljm_sl:
    add x2, x0, #16
    cmp x2, x26
    b.hi .Ljm_sc
    ldr q0, [x0]
    cmeq v1.16b, v0.16b, v28.16b
    cmeq v2.16b, v0.16b, v29.16b
    orr v1.16b, v1.16b, v2.16b
    shrn v1.8b, v1.8h, #4
    fmov x3, d1
    cbnz x3, .Ljm_sc
    str q0, [x1], #16
    add x0, x0, #16
    b .Ljm_sl
.Ljm_sc:
    cmp x0, x26
    b.hs .Ljm_done
    ldrb w8, [x0], #1
    strb w8, [x1], #1
    cmp w8, #34
    b.eq .Ljm_loop
    cmp w8, #92
    b.ne .Ljm_sl
    cmp x0, x26
    b.hs .Ljm_done
    ldrb w8, [x0], #1
    strb w8, [x1], #1
    b .Ljm_sl
.Ljm_done:
    strb wzr, [x1]
    mov x0, x28
    b .Lj_exit

// op 12: countMatches(ndjson=x20, key=x21, val=x22) -> i64
// Rare-Value-First 64B/iter NEON addp 64-bit bitmask scanner (1 fmov per 64 bytes!)
// Compares `"key"` in-place (supports empty key and arbitrarily long keys, #92).
.Lj_op_count:
    mov x0, x21
    bl .Lj_strlen
    mov x27, x0                     // key_len (may be 0 or > 120!)
    mov x0, x22
    bl .Lj_strlen
    mov x28, x0                     // val_len
    add x4, x27, #2                 // kq_len = key_len + 2
    mov x10, #0                     // count = 0

    // Empty val ("") uses key-first path; non-empty val uses rare-value-first 64B NEON!
    cbz x28, .Ljc_key_first
    cmp x25, x28
    b.lo .Ljc_done

    // Pin 1-bit-per-lane addp mask in v20 = {1,2,4,8,16,32,64,128} x 2
    movz x8, #0x0201
    movk x8, #0x0804, lsl #16
    movk x8, #0x2010, lsl #32
    movk x8, #0x8040, lsl #48
    dup v20.2d, x8

    sub x5, x28, #1                 // vlast_off = val_len - 1
    ldrb w6, [x22, #0]
    dup v16.16b, w6                 // v16 = splat(val[0])
    ldrb w6, [x22, x5]
    dup v17.16b, w6                 // v17 = splat(val[vlen-1])

    mov x0, x20                     // p = ndjson
    sub x11, x26, x28               // last valid start for val

.Ljc_rv64:
    add x12, x0, #63
    cmp x12, x11
    b.hi .Ljc_rv16
    ldp q0, q1, [x0]                // p[0..31]
    ldp q2, q3, [x0, #32]           // p[32..63]
    cmeq v0.16b, v0.16b, v16.16b
    cmeq v1.16b, v1.16b, v16.16b
    cmeq v2.16b, v2.16b, v16.16b
    cmeq v3.16b, v3.16b, v16.16b
    cbz x5, .Ljc_rv64_m
    add x14, x0, x5
    ldp q4, q5, [x14]
    ldp q6, q7, [x14, #32]
    cmeq v4.16b, v4.16b, v17.16b
    cmeq v5.16b, v5.16b, v17.16b
    cmeq v6.16b, v6.16b, v17.16b
    cmeq v7.16b, v7.16b, v17.16b
    and v0.16b, v0.16b, v4.16b
    and v1.16b, v1.16b, v5.16b
    and v2.16b, v2.16b, v6.16b
    and v3.16b, v3.16b, v7.16b
.Ljc_rv64_m:
    // Pack ALL 64 lanes into ONE 64-bit bitmask in x7 (single fmov!)
    and v0.16b, v0.16b, v20.16b
    and v1.16b, v1.16b, v20.16b
    and v2.16b, v2.16b, v20.16b
    and v3.16b, v3.16b, v20.16b
    addp v0.16b, v0.16b, v1.16b
    addp v2.16b, v2.16b, v3.16b
    addp v0.16b, v0.16b, v2.16b
    addp v0.16b, v0.16b, v0.16b
    fmov x7, d0
    cbnz x7, .Ljc_rv_hit
    add x0, x0, #64
    b .Ljc_rv64

.Ljc_rv_hit:
    rbit x8, x7
    clz x8, x8                      // lane 0..63
    sub x9, x7, #1
    and x7, x7, x9                  // clear lowest set bit
    add x13, x0, x8                 // cand = p + lane (points at val[0])
    bl .Ljc_check_val_cand
    cbnz x7, .Ljc_rv_hit
    add x0, x0, #64
    b .Ljc_rv64

.Ljc_rv16:
    // Tail scalar check for remaining bytes [x0 .. x11]
    cmp x0, x11
    b.hi .Ljc_done
    ldrb w15, [x0]
    ldrb w16, [x22]
    cmp w15, w16
    b.ne .Ljc_rvt_nx
    mov x13, x0
    bl .Ljc_check_val_cand
.Ljc_rvt_nx:
    add x0, x0, #1
    b .Ljc_rv16

// Shared value-first candidate verifier (#479): x13=cand (at val[0]), increments x10 on match.
// Preserves x0, x4, x5, x7, x11, x20..x28, v16, v17, v20.
.Ljc_check_val_cand:
    mov x14, #1
.Ljc_cv_vl:
    cmp x14, x28
    b.hs .Ljc_cv_vok
    ldrb w15, [x13, x14]
    ldrb w16, [x22, x14]
    cmp w15, w16
    b.ne .Ljc_cv_ret
    add x14, x14, #1
    b .Ljc_cv_vl
.Ljc_cv_vok:
    cmp x13, x20
    b.ls .Ljc_cv_ret
    sub x14, x13, #1
    ldrb w15, [x14]
    cmp w15, #34                    // preceded by '"'?
    b.eq .Ljc_cv_q
    // Raw token: must be followed by delimiter (',' '}' ']' ws or EOF)
    add x15, x13, x28
    cmp x15, x26
    b.hs .Ljc_cv_raw_ok
    ldrb w16, [x15]
    cmp w16, #44
    b.eq .Ljc_cv_raw_ok
    cmp w16, #125
    b.eq .Ljc_cv_raw_ok
    cmp w16, #93
    b.eq .Ljc_cv_raw_ok
    cmp w16, #32
    b.hi .Ljc_cv_ret
.Ljc_cv_raw_ok:
    mov x14, x13                    // cursor just past ':'/ws
    b .Ljc_cv_bw1
.Ljc_cv_q:
    // Quoted value: MUST be followed by closing '"'
    add x15, x13, x28
    cmp x15, x26
    b.hs .Ljc_cv_ret
    ldrb w16, [x15]
    cmp w16, #34
    b.ne .Ljc_cv_ret
.Ljc_cv_bw1:
    cmp x14, x20
    b.ls .Ljc_cv_ret
    sub x14, x14, #1
    ldrb w15, [x14]
    cmp w15, #58                    // ':'
    b.eq .Ljc_cv_bw2
    cmp w15, #32
    b.eq .Ljc_cv_bw1
    cmp w15, #9
    b.eq .Ljc_cv_bw1
    cmp w15, #10
    b.eq .Ljc_cv_bw1
    cmp w15, #13
    b.eq .Ljc_cv_bw1
    b .Ljc_cv_ret
.Ljc_cv_bw2:
    cmp x14, x20
    b.ls .Ljc_cv_ret
    sub x14, x14, #1
    ldrb w15, [x14]
    cmp w15, #34                    // closing '"' of `"key"`
    b.eq .Ljc_cv_kchk
    cmp w15, #32
    b.eq .Ljc_cv_bw2
    cmp w15, #9
    b.eq .Ljc_cv_bw2
    cmp w15, #10
    b.eq .Ljc_cv_bw2
    cmp w15, #13
    b.eq .Ljc_cv_bw2
    b .Ljc_cv_ret
.Ljc_cv_kchk:
    // Closing '"' of key is at x14 -> opening '"' must be at x14 - (key_len + 1)
    add x15, x27, #1
    add x16, x20, x15
    cmp x14, x16
    b.lo .Ljc_cv_ret
    sub x14, x14, x15               // cand_key_start (opening '"')
    ldrb w15, [x14]
    cmp w15, #34
    b.ne .Ljc_cv_ret
    // Reject escaped opening quote (e.g. my\"state) without reading before ndjson (#371)
    cmp x14, x20
    b.ls .Ljc_cv_kcmp
    ldrb w15, [x14, #-1]
    cmp w15, #92
    b.eq .Ljc_cv_ret
.Ljc_cv_kcmp:
    add x16, x14, #1                // key bytes start
    mov x17, #0
.Ljc_cv_kbl:
    cmp x17, x27
    b.hs .Ljc_cv_inc
    ldrb w15, [x16, x17]
    ldrb w19, [x21, x17]
    cmp w15, w19
    b.ne .Ljc_cv_ret
    add x17, x17, #1
    b .Ljc_cv_kbl
.Ljc_cv_inc:
    add x10, x10, #1
.Ljc_cv_ret:
    ret

.Ljc_key_first:
    sub x5, x4, #1                  // nlen - 1 = key_len + 1
    mov w6, #34                     // when key_len == 0, quoted[1] is closing '"'
    cbz x27, 1f
    ldrb w6, [x21]                  // key[0]
1:  dup v1.16b, w6                  // v1 = splat(key[0] or '"')
    mov w8, #34
    dup v2.16b, w8                  // v2 = splat('"')

    mov x0, x20                     // p = ndjson
    cmp x25, x4
    b.lo .Ljc_done
    sub x11, x26, x4                // last valid start

.Ljc_vec32:
    add x12, x0, #32
    cmp x12, x11
    b.hi .Ljc_vec
    add x14, x0, #1
    add x15, x0, x5
    ldp q0, q4, [x14]               // p[1..32] == key[0]
    ldp q3, q5, [x15]               // p[nlen-1..+31] == '"'
    cmeq v0.16b, v0.16b, v1.16b
    cmeq v3.16b, v3.16b, v2.16b
    cmeq v4.16b, v4.16b, v1.16b
    cmeq v5.16b, v5.16b, v2.16b
    and v0.16b, v0.16b, v3.16b
    and v4.16b, v4.16b, v5.16b
    orr v6.16b, v0.16b, v4.16b
    shrn v6.8b, v6.8h, #4
    fmov x7, d6
    cbnz x7, .Ljc_v32_hit
    add x0, x0, #32
    b .Ljc_vec32
.Ljc_v32_hit:
    shrn v0.8b, v0.8h, #4
    fmov x7, d0
    cbnz x7, .Ljc_vcand
    add x0, x0, #16
    shrn v4.8b, v4.8h, #4
    fmov x7, d4
    cbnz x7, .Ljc_vcand
    add x0, x0, #16
    b .Ljc_vec32

.Ljc_vec:
    add x12, x0, #16
    cmp x12, x11
    b.hi .Ljc_tail
    ldr q0, [x0, #1]                // p[1..16] == key[0]
    ldr q3, [x0, x5]                // p[nlen-1..+15] == '"'
    cmeq v0.16b, v0.16b, v1.16b
    cmeq v3.16b, v3.16b, v2.16b
    and v0.16b, v0.16b, v3.16b
    shrn v0.8b, v0.8h, #4
    fmov x7, d0
    cbz x7, .Ljc_vnext
.Ljc_vcand:
    rbit x8, x7
    clz x8, x8
    lsr x9, x8, #2                  // lane 0..15
    add x13, x0, x9                 // cand = p + lane
    bl .Ljc_check_key_cand
    lsl x9, x9, #2
    mov x8, #15
    lsl x8, x8, x9
    bic x7, x7, x8
    cbnz x7, .Ljc_vcand
.Ljc_vnext:
    add x0, x0, #16
    b .Ljc_vec32

.Ljc_tail:
    cmp x0, x11
    b.hi .Ljc_done
    ldrb w14, [x0]
    cmp w14, #34
    b.ne .Ljc_tn
    mov x13, x0
    bl .Ljc_check_key_cand
.Ljc_tn:
    add x0, x0, #1
    b .Ljc_tail

// Shared key-first candidate verifier (#479): x13=cand (at opening '"'), increments x10 on match.
// Preserves x0, x4, x5, x7, x9, x11, x20..x28, v1, v2.
.Ljc_check_key_cand:
    ldrb w14, [x13]
    cmp w14, #34                    // opening '"'?
    b.ne .Ljc_ck_ret
    ldrb w14, [x13, x5]
    cmp w14, #34                    // closing '"'?
    b.ne .Ljc_ck_ret
    // Reject escaped opening quote (e.g. my\"state) without reading before ndjson (#371)
    cmp x13, x20
    b.ls .Ljc_ck_kcmp
    ldrb w14, [x13, #-1]
    cmp w14, #92
    b.eq .Ljc_ck_ret
.Ljc_ck_kcmp:
    add x19, x13, #1
    mov x14, #0
.Ljc_ck_kl:
    cmp x14, x27
    b.hs .Ljc_ck_khit
    ldrb w15, [x19, x14]
    ldrb w16, [x21, x14]
    cmp w15, w16
    b.ne .Ljc_ck_ret
    add x14, x14, #1
    b .Ljc_ck_kl
.Ljc_ck_khit:
    // After `"key"`: skip ws (32,9,10,13), expect ':', skip ws (32,9,10,13), match val
    add x13, x13, x4
.Ljc_ck_ws1:
    cmp x13, x26
    b.hs .Ljc_ck_ret
    ldrb w15, [x13]
    cmp w15, #32
    b.eq 1f
    cmp w15, #9
    b.eq 1f
    cmp w15, #10
    b.eq 1f
    cmp w15, #13
    b.ne 2f
1:  add x13, x13, #1
    b .Ljc_ck_ws1
2:  cmp w15, #58                    // ':'
    b.ne .Ljc_ck_ret
    add x13, x13, #1
.Ljc_ck_ws2:
    cmp x13, x26
    b.hs .Ljc_ck_ret
    ldrb w15, [x13]
    cmp w15, #32
    b.eq 3f
    cmp w15, #9
    b.eq 3f
    cmp w15, #10
    b.eq 3f
    cmp w15, #13
    b.ne 4f
3:  add x13, x13, #1
    b .Ljc_ck_ws2
4:  mov x17, #0                     // is_quoted
    cmp w15, #34
    b.ne .Ljc_ck_vcmp_go
    mov x17, #1
    add x13, x13, #1
.Ljc_ck_vcmp_go:
    add x14, x13, x28
    cmp x14, x26
    b.hi .Ljc_ck_ret
    mov x14, #0
.Ljc_ck_vcmp:
    cmp x14, x28
    b.hs .Ljc_ck_vend
    ldrb w15, [x13, x14]
    ldrb w16, [x22, x14]
    cmp w15, w16
    b.ne .Ljc_ck_ret
    add x14, x14, #1
    b .Ljc_ck_vcmp
.Ljc_ck_vend:
    cbz x17, .Ljc_ck_vraw
    // Quoted: next byte MUST be '"'
    add x15, x13, x28
    cmp x15, x26
    b.hs .Ljc_ck_ret
    ldrb w16, [x15]
    cmp w16, #34
    b.ne .Ljc_ck_ret
    add x10, x10, #1
    ret
.Ljc_ck_vraw:
    // Raw value (number/bool/null) must be non-empty (#366) and followed by delimiter
    cbz x28, .Ljc_ck_ret
    add x15, x13, x28
    cmp x15, x26
    b.hs .Ljc_ck_vinc
    ldrb w16, [x15]
    cmp w16, #44
    b.eq .Ljc_ck_vinc
    cmp w16, #125
    b.eq .Ljc_ck_vinc
    cmp w16, #93
    b.eq .Ljc_ck_vinc
    cmp w16, #32
    b.ls .Ljc_ck_vinc
    ret
.Ljc_ck_vinc:
    add x10, x10, #1
.Ljc_ck_ret:
    ret

.Ljc_done:
    mov x0, x10
    b .Lj_exit

.Lj_ret_opt:
    mov x0, x23
.Lj_exit:
    ldp x27, x28, [sp], #16
    ldp x25, x26, [sp], #16
    ldp x23, x24, [sp], #16
    ldp x21, x22, [sp], #16
    ldp x19, x20, [sp], #16
    ldp x29, x30, [sp], #16
    ret
