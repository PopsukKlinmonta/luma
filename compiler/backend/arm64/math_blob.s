.text
.p2align 3
// HELPER_MATH_OP(x0=op, x1=a_bits, x2=b_bits) -> x0=res_bits
// op: 0=floor 1=ceil 2=round 3=trunc 4=fmod 5=sin 6=cos 7=tan
//     8=exp 9=ln 10=log2 11=log10 12=pow 13=atan 14=atan2 15=asin 16=acos
// Note: ops 0..3 (floor/ceil/round/trunc) are emitted inline by the full
// compiler (.Lac_math_rnd), but retained here because the self-hosted ARM64
// compiler (compiler_selfhost/src/backend/arm64/codegen.lm) still calls them.
// Pure IEEE-754 double precision, zero external calls, 100% position-independent.
.globl _luma_a64_math_start
_luma_a64_math_start:
    fmov d0, x1
    fmov d1, x2
    cmp x0, #0
     b.eq .Lfloor
    cmp x0, #1
     b.eq .Lceil
    cmp x0, #2
     b.eq .Lround
    cmp x0, #3
     b.eq .Ltrunc
    cmp x0, #4
     b.eq .Lfmod
    cmp x0, #5
     b.eq .Lsin
    cmp x0, #6
     b.eq .Lcos
    cmp x0, #7
     b.eq .Ltan
    cmp x0, #8
     b.eq .Lexp
    cmp x0, #9
     b.eq .Lln
    cmp x0, #10
    b.eq .Llog2
    cmp x0, #11
    b.eq .Llog10
    cmp x0, #12
    b.eq .Lpow
    cmp x0, #13
    b.eq .Latan
    cmp x0, #14
    b.eq .Latan2
    cmp x0, #15
    b.eq .Lasin
    cmp x0, #16
    b.eq .Lacos
    fmov x0, d0
    ret

// Ops 0..3 are retained for the self-hosted ARM64 compiler; the full compiler emits frint* inline.
.Lfloor: frintm d0, d0
    fmov x0, d0
    ret
.Lceil:  frintp d0, d0
    fmov x0, d0
    ret
.Lround: frinta d0, d0
    fmov x0, d0
    ret
.Ltrunc: frintz d0, d0
    fmov x0, d0
    ret
.Lfmod:
    // Exact IEEE-754 binary long-division fmod(d0=x, d1=y) -> x0 (bits)
    fmov x0, d0
    fmov x1, d1
    and x9, x0, #0x8000000000000000     // sign of x
    and x2, x0, #0x7FFFFFFFFFFFFFFF     // ax = |x|
    and x3, x1, #0x7FFFFFFFFFFFFFFF     // ay = |y|
    mov x4, #0x7FF0000000000000
    cbz x3, .Lfmod_nan                  // y == 0
    cmp x2, x4
    b.hs .Lfmod_nan                     // x is Inf or NaN
    cmp x3, x4
    b.hi .Lfmod_nan                     // y is NaN
    cmp x2, x3
    b.lo .Lfmod_ret_x                   // |x| < |y| (also handles y == Inf, x == 0)
    b.eq .Lfmod_ret_zero                // |x| == |y| -> +-0.0
    // Unpack ex (x4), mx (x5) with bit 52 set
    lsr x4, x2, #52
    and x5, x2, #0x000FFFFFFFFFFFFF
    cbnz x4, 1f
    clz x6, x5
    sub x6, x6, #11                     // shift so bit 52 is set
    lsl x5, x5, x6
    mov x4, #1
    sub x4, x4, x6
    b 2f
1:  orr x5, x5, #0x0010000000000000
2:  // Unpack ey (x6), my (x7) with bit 52 set
    lsr x6, x3, #52
    and x7, x3, #0x000FFFFFFFFFFFFF
    cbnz x6, 3f
    clz x8, x7
    sub x8, x8, #11
    lsl x7, x7, x8
    mov x6, #1
    sub x6, x6, x8
    b 4f
3:  orr x7, x7, #0x0010000000000000
4:  subs x8, x4, x6                     // n = ex - ey
    b.eq 6f
5:  cmp x5, x7
    b.lo 51f
    sub x5, x5, x7
    cbz x5, .Lfmod_ret_zero
51: lsl x5, x5, #1
    subs x8, x8, #1
    b.ne 5b
6:  cmp x5, x7
    b.lo 7f
    sub x5, x5, x7
    cbz x5, .Lfmod_ret_zero
7:  // Normalize mx (x5) so bit 52 is set, adjusting ey (x6)
    clz x8, x5
    sub x8, x8, #11
    lsl x5, x5, x8
    sub x6, x6, x8
    cmp x6, #0
    b.le 8f
    and x5, x5, #0x000FFFFFFFFFFFFF
    orr x0, x9, x6, lsl #52
    orr x0, x0, x5
    ret
8:  mov x8, #1
    sub x8, x8, x6
    lsr x5, x5, x8
    orr x0, x9, x5
    ret
.Lfmod_ret_zero:
    mov x0, x9
.Lfmod_ret_x:
    ret
.Lfmod_nan:
    mov x0, #0x7FF8000000000000
    ret

// .Lsincos_fn(d0=x) -> d0=sin, d1=cos (clobbers d2..d7, x9..x11)
// 5-part exact Cody-Waite reduction up to |x| <= 1.5e12, NaN above, preserves sin(-0.0) (#113)
.Lsincos_fn:
    fcmp d0, #0.0
    b.vs .Lsc_nan
    b.ne 10f
    fmov d1, #1.0               // sin(+-0.0) = +-0.0, cos(+-0.0) = 1.0
    ret
10: fabs d2, d0
    adr x9, .Lc_trig_lim
    ldr d3, [x9]                // 1.5e12
    fcmp d2, d3
    b.gt .Lsc_nan
    adr x9, .Lc_inv_pi2
    ldr d2, [x9]                // inv_pi2
    fmul d2, d0, d2
    frinta d2, d2               // k (double)
    fcvtzs x10, d2              // k (int64)
    adr x9, .Lc_pi2_p0
    ldr d3, [x9, #0]
    fmsub d0, d2, d3, d0
    ldr d3, [x9, #8]
    fmsub d0, d2, d3, d0
    ldr d3, [x9, #16]
    fmsub d0, d2, d3, d0
    ldr d3, [x9, #24]
    fmsub d0, d2, d3, d0
    ldr d3, [x9, #32]
    fmsub d0, d2, d3, d0
    fmul d2, d0, d0             // r2
    fmov d5, #1.0               // one
    fmov d3, #1.0               // s = 1
    adr x9, .Lc_sin_c
    mov w11, #8
1:  ldr d4, [x9], #8
    fmul d4, d4, d2
    fmsub d3, d4, d3, d5        // s = 1 - (c*r2)*s
    subs w11, w11, #1
    b.ne 1b
    fmul d3, d3, d0             // s *= r
    fmov d4, #1.0               // c = 1
    adr x9, .Lc_cos_c
    mov w11, #9
2:  ldr d6, [x9], #8
    fmul d6, d6, d2
    fmsub d4, d6, d4, d5        // c = 1 - (coef*r2)*c
    subs w11, w11, #1
    b.ne 2b
    and x10, x10, #3
    cmp x10, #0
    b.eq 3f
    cmp x10, #1
    b.eq 4f
    cmp x10, #2
    b.eq 5f
    fneg d0, d4
    fmov d1, d3
    ret
3:  fmov d0, d3
    fmov d1, d4
    ret
4:  fmov d0, d4
    fneg d1, d3
    ret
5:  fneg d0, d3
    fneg d1, d4
    ret
.Lsc_nan:
    adr x9, .Lc_qnan
    ldr d0, [x9]
    fmov d1, d0
    ret

.Lsin:
    str x30, [sp, #-16]!
    bl .Lsincos_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret
.Lcos:
    str x30, [sp, #-16]!
    bl .Lsincos_fn
    fmov x0, d1
    ldr x30, [sp], #16
    ret
.Ltan:
    str x30, [sp, #-16]!
    bl .Lsincos_fn
    fdiv d0, d0, d1
    fmov x0, d0
    ldr x30, [sp], #16
    ret

// .Lexp_fn(d0=x) -> d0=exp(x) (clobbers d2..d5, x9..x11
// preserves d1!
.Lexp_fn:
    adr x9, .Lc_exp_hi
    ldr d2, [x9]
    fcmp d0, d2
    b.vs .Le_ret
    b.gt .Le_inf
    adr x9, .Lc_exp_lo
    ldr d2, [x9]
    fcmp d0, d2
    b.lt .Le_zero
    adr x9, .Lc_inv_ln2
    ldr d2, [x9]
    fmul d2, d0, d2
    frinta d2, d2               // k (double)
    fcvtzs x10, d2              // k (int64)
    adr x9, .Lc_ln2_hi
    ldr d3, [x9]
    adr x9, .Lc_ln2_lo
    ldr d4, [x9]
    fmsub d0, d2, d3, d0
    fmsub d0, d2, d4, d0        // r
    fmov d5, #1.0
    fmov d2, #1.0               // p = 1
    adr x9, .Lc_exp_c
    mov w11, #13
1:  ldr d3, [x9], #8
    fmul d2, d2, d0
    fmadd d2, d2, d3, d5        // p = 1 + p*r*c
    subs w11, w11, #1
    b.ne 1b
    cmp x10, #-1022
    b.lt 2f
    cmp x10, #1023
    b.gt 3f
    add x10, x10, #1023
    lsl x10, x10, #52
    fmov d3, x10
    fmul d0, d2, d3
    ret
3:  add x10, x10, #1022         // k == 1024 (#631): scale by 2^(k-1) then * 2.0
    lsl x10, x10, #52
    fmov d3, x10
    fmul d2, d2, d3
    fmov d3, #2.0
    fmul d0, d2, d3
    ret
2:  add x10, x10, #1535
    lsl x10, x10, #52
    fmov d3, x10
    fmul d2, d2, d3
    adr x9, .Lc_scale_dn
    ldr d3, [x9]
    fmul d0, d2, d3
    ret
.Le_inf:
    adr x9, .Lc_pinf
    ldr d0, [x9]
    ret
.Le_zero:
    fmov d0, xzr
.Le_ret:
    ret

.Lexp:
    str x30, [sp, #-16]!
    bl .Lexp_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret

// .Lln_core(d0=x) -> d4=ln(m) (or special qNaN/-Inf/+Inf), x10=e (or 0 on special)
// Clobbers d0, d2..d5, x9..x11. Preserves d1, d6!
.Lln_core:
    fcmp d0, #0.0
    b.vs .Lln_nan
    b.lt .Lln_nan
    b.eq .Lln_ninf
    fmov x9, d0
    adr x10, .Lc_pinf
    ldr x11, [x10]
    cmp x9, x11
    b.eq .Lln_pinf
    ubfx x10, x9, #52, #11
    sub x10, x10, #1023         // e
    cmn x10, #1023
    b.ne 1f
    adr x11, .Lc_two54
    ldr d2, [x11]
    fmul d0, d0, d2
    fmov x9, d0
    ubfx x10, x9, #52, #11
    sub x10, x10, #1077         // e - 54
1:  movz x11, #0x3FF0, lsl #48
    and x9, x9, #0x000FFFFFFFFFFFFF
    orr x9, x9, x11
    fmov d0, x9
    adr x11, .Lc_sqrt2
    ldr d2, [x11]
    fcmp d0, d2
    b.le 2f
    fmov d2, #0.5
    fmul d0, d0, d2
    add x10, x10, #1
2:  fmov d5, #1.0
    fsub d2, d0, d5             // m - 1
    fadd d0, d0, d5             // m + 1
    fdiv d2, d2, d0             // t
    fmul d3, d2, d2             // t2
    fmov d4, xzr                // p = 0
    adr x9, .Lc_ln_c
    mov w11, #14
3:  ldr d0, [x9], #8
    fmadd d4, d4, d3, d0        // p = p*t2 + c
    subs w11, w11, #1
    b.ne 3b
    fmul d4, d4, d2
    fmov d5, #2.0
    fmul d4, d4, d5             // 2*t*p = ln(m)
    ret
.Lln_nan:  adr x9, .Lc_qnan
    ldr d4, [x9]
    mov x10, #0
    ret
.Lln_ninf: adr x9, .Lc_ninf
    ldr d4, [x9]
    mov x10, #0
    ret
.Lln_pinf: adr x9, .Lc_pinf
    ldr d4, [x9]
    mov x10, #0
    ret

// .Lln_fn(d0=x) -> d0=ln(x) (clobbers d2..d5, x9..x11; preserves d1, d6!)
.Lln_fn:
    str x30, [sp, #-16]!
    bl .Lln_core
    scvtf d5, x10
    adr x9, .Lc_ln2
    ldr d0, [x9]
    fmadd d0, d5, d0, d4
    ldr x30, [sp], #16
    ret

.Lln:
    str x30, [sp, #-16]!
    bl .Lln_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret
.Llog2:
    str x30, [sp, #-16]!
    bl .Lln_core
    scvtf d5, x10
    adr x9, .Lc_inv_ln2
    ldr d2, [x9]
    fmadd d0, d4, d2, d5        // ln(m)/ln(2) + e (exact for all 2^k!)
    fmov x0, d0
    ldr x30, [sp], #16
    ret
.Llog10:
    str x30, [sp, #-16]!
    fmov d6, d0                 // save original x
    bl .Lln_fn
    adr x9, .Lc_inv_ln10
    ldr d2, [x9]
    fmul d0, d0, d2
    fcmp d0, #0.0
    b.vs .Llog10_done
    b.lt .Llog10_done
    fmov d2, #23.0
    fcmp d0, d2
    b.ge .Llog10_done
    frinta d2, d0               // nearest whole k (f64)
    fcvtzs x9, d2               // k (int64)
    cmp x9, #22
    b.hi .Llog10_done
    fmov d3, #1.0
    fmov d4, #10.0
    mov x10, x9
    cbz x10, 2f
1:  fmul d3, d3, d4
    subs x10, x10, #1
    b.ne 1b
2:  fcmp d3, d6
    b.ne .Llog10_done
    fmov d0, d2                 // exact 10^k == x -> return exact k
.Llog10_done:
    fmov x0, d0
    ldr x30, [sp], #16
    ret

.Lpow:
    // C Annex F special cases (#111, #157, #632)
    fcmp d1, #0.0
    b.ne 1f
    fmov d0, #1.0
    fmov x0, d0
    ret
1:  fmov d2, #1.0
    fcmp d0, d2
    b.ne 10f
    fmov x0, d2
    ret
10: fcmp d0, d0
    b.vs .Lpow_qnan_leaf
    fcmp d1, d1
    b.vs .Lpow_qnan_leaf
    // Check if y is +-Inf
    fmov x9, d1
    and x10, x9, #0x7FFFFFFFFFFFFFFF
    mov x11, #0x7FF0000000000000
    cmp x10, x11
    b.ne .Lpow_y_fin
    fabs d3, d0
    fcmp d3, d2                 // d2 == 1.0
    b.eq .Lpow_ret_one          // pow(-1.0, +-Inf) == 1.0
    cset w12, gt                // 1 if |x| > 1.0, 0 if |x| < 1.0
    lsr x9, x9, #63             // 1 if y == -Inf, 0 if y == +Inf
    eor w12, w12, w9            // 1 -> +Inf, 0 -> +0.0
    cbnz w12, .Lpow_ret_pinf
    mov x0, xzr
    ret
.Lpow_ret_one:
    fmov x0, d2
    ret
.Lpow_ret_pinf:
    mov x0, x11
    ret
.Lpow_y_fin:
    // Check if x is +-0.0 or +-Inf (y is finite nonzero)
    fmov x9, d0
    and x10, x9, #0x7FFFFFFFFFFFFFFF
    cbz x10, .Lpow_x_zero_or_inf
    cmp x10, x11
    b.ne .Lpow_fin
.Lpow_x_zero_or_inf:
    mov w12, #0
    frintz d3, d1
    fcmp d3, d1
    b.ne 16f
    fabs d3, d1
    movz x1, #0x4340, lsl #48   // 2^53 (all doubles >= 2^53 are even)
    fmov d4, x1
    fcmp d3, d4
    b.hs 16f
    fcvtzs x12, d1
    and x12, x12, #1            // 1 iff y is an odd integer
16: and x9, x9, #0x8000000000000000
    cbnz x12, 17f
    mov x9, #0
17: fcmp d1, #0.0
    cset w1, lt                 // 1 if y < 0, 0 if y > 0
    cbz x10, 18f                // x == +-0.0 -> Inf when y < 0
    eor w1, w1, #1              // x == +-Inf -> Inf when y > 0
18: mov x0, x9                  // +-0.0
    cbz w1, 19f
    orr x0, x9, x11             // +-Inf
19: ret
.Lpow_fin:
    // Exact integer exponent path via repeated squaring for |y| <= 1024
    frintz d2, d1
    fcmp d2, d1
    b.ne .Lpow_gen
    fabs d3, d1
    movz x9, #0x4090, lsl #48   // 1024.0
    fmov d4, x9
    fcmp d3, d4
    b.gt .Lpow_gen
    fcvtzs x9, d1               // n in [-1024, -1] U [1, 1024]
    cmp x9, #0
    cneg x10, x9, lt            // e = |n|
    fmov d2, #1.0               // res = 1.0
    fmov d3, d0                 // base = x
12: tbz x10, #0, 13f
    fmul d2, d2, d3
13: lsr x10, x10, #1
    cbz x10, 14f
    fmul d3, d3, d3
    b 12b
14: cmp x9, #0
    b.gt 15f
    // Negative integer exponent: fall back to exp(y*ln(|x|)) if res is not finite
    fmov x11, d2
    ubfx x11, x11, #52, #11
    cmp x11, #0x7FF
    b.eq .Lpow_gen
    fmov d3, #1.0
    fdiv d2, d3, d2
15: fmov x0, d2
    ret
.Lpow_qnan_leaf:
    adr x9, .Lc_qnan
    ldr x0, [x9]
    ret
.Lpow_gen:
    str x30, [sp, #-16]!
    fcmp d0, #0.0
    b.gt 3f
    frintz d2, d1
    fcmp d2, d1
    b.ne 4f
    fabs d3, d1
    movz x9, #0x4340, lsl #48   // 2^53 (all doubles >= 2^53 are even)
    fmov d4, x9
    mov x12, #0
    fcmp d3, d4
    b.hs 22f
    fcvtzs x12, d1
22: fneg d0, d0
    bl .Lln_fn
    fmul d0, d0, d1
    bl .Lexp_fn
    tbz x12, #0, 5f
    fneg d0, d0
5:  fmov x0, d0
    ldr x30, [sp], #16
    ret
3:  bl .Lln_fn
    fmul d0, d0, d1
    bl .Lexp_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret
4:  adr x9, .Lc_qnan
    ldr x0, [x9]
    ldr x30, [sp], #16
    ret

// .Latan_fn(d0=x) -> d0=atan(x) (clobbers d2..d5, x9..x11)
.Latan_fn:
    mov w10, #0
    fcmp d0, #0.0
    b.ge 1f
    orr w10, w10, #1
    fneg d0, d0
1:  fmov d5, #1.0
    fcmp d0, d5
    b.le 2f
    orr w10, w10, #2
    fdiv d0, d5, d0
2:  adr x9, .Lc_tan_pi12
    ldr d2, [x9]
    fcmp d0, d2
    b.le 3f
    orr w10, w10, #4
    adr x9, .Lc_sqrt3
    ldr d2, [x9]
    fmul d3, d0, d2
    fsub d3, d3, d5
    fadd d0, d0, d2
    fdiv d0, d3, d0
3:  fmul d2, d0, d0             // x2
    fmov d3, xzr                // p = 0
    adr x9, .Lc_atn_c
    mov w11, #14                // terms up to x^27/27 (#112)
4:  ldr d4, [x9], #8
    fmadd d3, d3, d2, d4
    subs w11, w11, #1
    b.ne 4b
    fmul d0, d0, d3             // r = x * p
    tbz w10, #2, 5f
    adr x9, .Lc_pi_6
    ldr d2, [x9]
    fadd d0, d0, d2
5:  tbz w10, #1, 6f
    adr x9, .Lc_pi_2
    ldr d2, [x9]
    fsub d0, d2, d0
6:  tbz w10, #0, 7f
    fneg d0, d0
7:  ret

.Latan:
    str x30, [sp, #-16]!
    bl .Latan_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret

// .Latan2_fn(d0=y, d1=x) -> d0 (C Annex F special cases, #111, #632)
.Latan2_fn:
    fcmp d0, d0
    b.vs 4f                     // y is NaN (#111)
    fcmp d1, d1
    b.vs 4f                     // x is NaN (#111)
    fmov x9, d0                 // y_bits
    fmov x10, d1                // x_bits
    and x11, x9, #0x7FFFFFFFFFFFFFFF   // |y|
    and x12, x10, #0x7FFFFFFFFFFFFFFF  // |x|
    cbz x11, .Lat2_y_zero       // y == +-0.0 -> +-0.0 (sx==0) or +-pi (sx==1)
    mov x0, #0x7FF0000000000000
    cmp x11, x0
    b.eq .Lat2_y_inf
    cmp x12, x0
    b.eq .Lat2_x_inf
    cbz x12, .Lat2_pi2          // x == +-0.0, y != 0 -> +-pi/2
    tbnz x10, #63, 2f           // x < 0
    fdiv d0, d0, d1
    b .Latan_fn
2:  str x30, [sp, #-16]!
    fmov d6, d0
    fdiv d0, d0, d1
    bl .Latan_fn
    adr x9, .Lc_pi
    ldr d2, [x9]
    fcmp d6, #0.0
    b.lt 21f
    fadd d0, d0, d2
    ldr x30, [sp], #16
    ret
21: fsub d0, d0, d2
    ldr x30, [sp], #16
    ret
.Lat2_y_zero:
    tbnz x10, #63, .Lat2_pi
    ret                         // d0 is already +-0.0
.Lat2_x_inf:
    tbnz x10, #63, .Lat2_pi
    and x9, x9, #0x8000000000000000
    fmov d0, x9                 // x == +Inf -> copysign(0.0, y)
    ret
.Lat2_y_inf:
    cmp x12, x0
    b.ne .Lat2_pi2              // y == +-Inf, x finite -> copysign(pi/2, y)
    tbnz x10, #63, .Lat2_3pi4
    adr x11, .Lc_pi_4
    b .Lat2_copysign
.Lat2_3pi4:
    adr x11, .Lc_3pi_4
    b .Lat2_copysign
.Lat2_pi:
    adr x11, .Lc_pi
    b .Lat2_copysign
.Lat2_pi2:
    adr x11, .Lc_pi_2
.Lat2_copysign:
    ldr x11, [x11]
    and x9, x9, #0x8000000000000000
    orr x11, x11, x9
    fmov d0, x11
    ret
4:  adr x9, .Lc_qnan
    ldr d0, [x9]
    ret

.Latan2:
    str x30, [sp, #-16]!
    bl .Latan2_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret
.Lasin:
    str x30, [sp, #-16]!
    fmov d5, #1.0
    fsub d2, d5, d0             // 1 - x (#112: avoid cancellation near +-1)
    fadd d3, d5, d0             // 1 + x
    fmul d2, d2, d3
    fsqrt d1, d2
    bl .Latan2_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret
.Lacos:
    str x30, [sp, #-16]!
    fmov d1, d0
    fmov d5, #1.0
    fsub d2, d5, d0             // 1 - x (#112)
    fadd d3, d5, d0             // 1 + x
    fmul d2, d2, d3
    fsqrt d0, d2
    bl .Latan2_fn
    fmov x0, d0
    ldr x30, [sp], #16
    ret

.p2align 3
.Lc_pi:       .quad 0x400921FB54442D18
.Lc_pi_2:     .quad 0x3FF921FB54442D18
.Lc_pi_4:     .quad 0x3FE921FB54442D18
.Lc_3pi_4:    .quad 0x4002D97C7F3321D2
.Lc_pi_6:     .quad 0x3FE0C152382D7365
.Lc_pi2_p0:   .quad 0x3FF9200000000000
              .quad 0x3F3FB40000000000
              .quad 0x3E74440000000000
              .quad 0x3D868C0000000000
              .quad 0x3C91A62633145C07
.Lc_trig_lim: .quad 0x4275D4B650000000
.Lc_inv_pi2:  .quad 0x3FE45F306DC9C883
.Lc_ln2_hi:   .quad 0x3FE62E42FEFA0000
.Lc_ln2_lo:   .quad 0x3D7CF79ABC9E3B3A
.Lc_inv_ln2:  .quad 0x3FF71547652B82FE
.Lc_ln2:      .quad 0x3FE62E42FEFA39EF
.Lc_inv_ln10: .quad 0x3FDBCB7B1526E50D
.Lc_sqrt2:    .quad 0x3FF6A09E667F3BCD
.Lc_sqrt3:    .quad 0x3FFBB67AE8584CAA
.Lc_tan_pi12: .quad 0x3FD126145E9ECD58
.Lc_exp_hi:   .quad 0x40862E42FEFA39EF
.Lc_exp_lo:   .quad 0xC0874910D52D3052
.Lc_two54:    .quad 0x4350000000000000
.Lc_scale_dn: .quad 0x1FF0000000000000
.Lc_pinf:     .quad 0x7FF0000000000000
.Lc_ninf:     .quad 0xFFF0000000000000
.Lc_qnan:     .quad 0x7FF8000000000000
.Lc_sin_c:
    .quad 0x3F6E1E1E1E1E1E1E, 0x3F73813813813814
    .quad 0x3F7A41A41A41A41A, 0x3F829E4129E4129E, 0x3F8C71C71C71C71C
    .quad 0x3F98618618618618, 0x3FA999999999999A, 0x3FC5555555555555
.Lc_cos_c:
    .quad 0x3F6AC5701AC5701B, 0x3F71111111111111
    .quad 0x3F76816816816817, 0x3F7F07C1F07C1F08, 0x3F86C16C16C16C17
    .quad 0x3F92492492492492, 0x3FA1111111111111, 0x3FB5555555555555
    .quad 0x3FE0000000000000
.Lc_exp_c:
    .quad 0x3FB3B13B13B13B14, 0x3FB5555555555555, 0x3FB745D1745D1746
    .quad 0x3FB999999999999A, 0x3FBC71C71C71C71C, 0x3FC0000000000000
    .quad 0x3FC2492492492492, 0x3FC5555555555555, 0x3FC999999999999A
    .quad 0x3FD0000000000000, 0x3FD5555555555555, 0x3FE0000000000000
    .quad 0x3FF0000000000000
.Lc_ln_c:
    .quad 0x3FA2F684BDA12F68, 0x3FA47AE147AE147B, 0x3FA642C8590B2164
    .quad 0x3FA8618618618618, 0x3FAAF286BCA1AF28, 0x3FAE1E1E1E1E1E1E
    .quad 0x3FB1111111111111, 0x3FB3B13B13B13B14, 0x3FB745D1745D1746
    .quad 0x3FBC71C71C71C71C, 0x3FC2492492492492, 0x3FC999999999999A
    .quad 0x3FD5555555555555, 0x3FF0000000000000
.Lc_atn_c:
    .quad 0xBFA2F684BDA12F68, 0x3FA47AE147AE147B, 0xBFA642C8590B2164
    .quad 0x3FA8618618618618, 0xBFAAF286BCA1AF28, 0x3FAE1E1E1E1E1E1E
    .quad 0xBFB1111111111111, 0x3FB3B13B13B13B14, 0xBFB745D1745D1746
    .quad 0x3FBC71C71C71C71C, 0xBFC2492492492492, 0x3FC999999999999A
    .quad 0xBFD5555555555555, 0x3FF0000000000000
.globl _luma_a64_math_end
_luma_a64_math_end:
