// compiler/backend/arm64/prod_ext/ecc.s
// 100% Pure ARM64 Assembly: Constant-Time X25519 (RFC 7748), Ed25519 (RFC 8032), and P-256 (secp256r1).
// Uses native 64-bit mul/umulh + adds/adcs 4x64-bit field arithmetic (2^256 == 38 mod 2^255-19).

// ============================================================================
// 1. GF(2^255 - 19) in 4 x 64-bit limbs (little-endian, 32 bytes each)
// ============================================================================

// fe4_cswap(x0=a, x1=b, x2=swap_bit_0_or_1)
fe4_cswap:
    neg x2, x2                  // mask = 0 or -1
    ldp x3, x4, [x0, #0]
    ldp x5, x6, [x1, #0]
    eor x7, x3, x5
    and x7, x7, x2
    eor x3, x3, x7
    eor x5, x5, x7
    eor x7, x4, x6
    and x7, x7, x2
    eor x4, x4, x7
    eor x6, x6, x7
    stp x3, x4, [x0, #0]
    stp x5, x6, [x1, #0]
    ldp x3, x4, [x0, #16]
    ldp x5, x6, [x1, #16]
    eor x7, x3, x5
    and x7, x7, x2
    eor x3, x3, x7
    eor x5, x5, x7
    eor x7, x4, x6
    and x7, x7, x2
    eor x4, x4, x7
    eor x6, x6, x7
    stp x3, x4, [x0, #16]
    stp x5, x6, [x1, #16]
    ret

// fe4_add(x0=out, x1=a, x2=b) — (a + b) mod 2^255-19 (result < 2^256)
.p2align 4
fe4_add:
    ldp  x3, x4, [x1, #0]
    ldp  x5, x6, [x1, #16]
    ldp  x7, x8, [x2, #0]
    ldp  x9, x10, [x2, #16]
    mov  x12, #38
    adds x3, x3, x7
    adcs x4, x4, x8
    adcs x5, x5, x9
    adcs x6, x6, x10
    csel x11, x12, xzr, cs      // carry 0 or 1 -> fold carry * 38
    adds x3, x3, x11
    adcs x4, x4, xzr
    adcs x5, x5, xzr
    adcs x6, x6, xzr
    csel x11, x12, xzr, cs
    add  x3, x3, x11
    stp  x3, x4, [x0, #0]
    stp  x5, x6, [x0, #16]
    ret

// fe4_sub(x0=out, x1=a, x2=b) — (a - b) mod 2^255-19
.p2align 4
fe4_sub:
    ldp  x3, x4, [x1, #0]
    ldp  x5, x6, [x1, #16]
    ldp  x7, x8, [x2, #0]
    ldp  x9, x10, [x2, #16]
    mov  x12, #38
    subs x3, x3, x7
    sbcs x4, x4, x8
    sbcs x5, x5, x9
    sbcs x6, x6, x10
    // If borrow (C==0), subtract 38 (since adding 2^256 - 38 = 2*p is mod 2^256 subtracting 38!)
    csel x11, x12, xzr, cc
    subs x3, x3, x11
    sbcs x4, x4, xzr
    sbcs x5, x5, xzr
    sbcs x6, x6, xzr
    csel x11, x12, xzr, cc
    sub  x3, x3, x11
    stp  x3, x4, [x0, #0]
    stp  x5, x6, [x0, #16]
    ret

// fe4_add_sub(x0=out_sum, x1=out_diff, x2=a, x3=b) — computes (a+b, a-b) mod 2^255-19 in one pass (zero-spill, alias-safe)
.p2align 4
fe4_add_sub:
    ldp  x4, x5, [x2, #0]
    ldp  x6, x7, [x2, #16]
    ldp  x8, x9, [x3, #0]
    ldp  x10, x11, [x3, #16]
    mov  x2, #38
    adds x12, x4, x8
    adcs x13, x5, x9
    adcs x14, x6, x10
    adcs x15, x7, x11
    csel x3,  x2, xzr, cs
    adds x12, x12, x3
    adcs x13, x13, xzr
    adcs x14, x14, xzr
    adcs x15, x15, xzr
    csel x3,  x2, xzr, cs
    add  x12, x12, x3
    stp  x12, x13, [x0, #0]
    stp  x14, x15, [x0, #16]
    subs x4,  x4, x8
    sbcs x5,  x5, x9
    sbcs x6,  x6, x10
    sbcs x7,  x7, x11
    csel x3,  x2, xzr, cc
    subs x4,  x4, x3
    sbcs x5,  x5, xzr
    sbcs x6,  x6, xzr
    sbcs x7,  x7, xzr
    csel x3,  x2, xzr, cc
    sub  x4,  x4, x3
    stp  x4,  x5, [x1, #0]
    stp  x6,  x7, [x1, #16]
    ret

// fe4_mul(x0=out, x1=a, x2=b) — 100% ZERO-SPILL IN-REGISTER 4x64->256 mod 2^255-19 (x0..x17 only!)
.p2align 4
fe4_mul:
    // a0..a3 = x3..x6, b0..b3 = x7..x10 (x1, x2 free immediately after load!)
    ldp x3, x4, [x1, #0]
    ldp x5, x6, [x1, #16]
    ldp x7, x8, [x2, #0]
    ldp x9, x10, [x2, #16]
    // p0..p7 = x11, x12, x13, x14, x15, x16, x17, x5 (x5 freed after Row 2!)
    // Row 0: a0 (x3) * b0..b3 -> p0..p4 (x11..x15), temps = x1, x2, x16
    mul   x11, x3, x7
    umulh x12, x3, x7
    mul   x1,  x3, x8
    umulh x13, x3, x8
    mul   x2,  x3, x9
    umulh x14, x3, x9
    mul   x16, x3, x10
    umulh x15, x3, x10
    adds  x12, x12, x1
    adcs  x13, x13, x2
    adcs  x14, x14, x16
    adc   x15, x15, xzr

    // Row 1: a1 (x4) * b0..b3 += p1..p5 (x12..x16), temps = x1, x2, x3, x17 (x3 dead!)
    mul   x1,  x4, x7
    mul   x2,  x4, x8
    mul   x3,  x4, x9
    mul   x17, x4, x10
    adds  x12, x12, x1
    adcs  x13, x13, x2
    adcs  x14, x14, x3
    adcs  x15, x15, x17
    adc   x16, xzr, xzr
    umulh x1,  x4, x7
    umulh x2,  x4, x8
    umulh x3,  x4, x9
    umulh x17, x4, x10
    adds  x13, x13, x1
    adcs  x14, x14, x2
    adcs  x15, x15, x3
    adc   x16, x16, x17

    // Row 2: a2 (x5) * b0..b3 += p2..p6 (x13..x17), temps = x1, x2, x3, x4 (x4 dead!)
    mul   x1,  x5, x7
    mul   x2,  x5, x8
    mul   x3,  x5, x9
    mul   x4,  x5, x10
    adds  x13, x13, x1
    adcs  x14, x14, x2
    adcs  x15, x15, x3
    adcs  x16, x16, x4
    adc   x17, xzr, xzr
    umulh x1,  x5, x7
    umulh x2,  x5, x8
    umulh x3,  x5, x9
    umulh x4,  x5, x10
    adds  x14, x14, x1
    adcs  x15, x15, x2
    adcs  x16, x16, x3
    adc   x17, x17, x4

    // Row 3: a3 (x6) * b0..b3 += p3..p7 (x14..x17, x5), temps = x1, x2, x3, x4 (x5 dead!)
    mul   x1,  x6, x7
    mul   x2,  x6, x8
    mul   x3,  x6, x9
    mul   x4,  x6, x10
    adds  x14, x14, x1
    adcs  x15, x15, x2
    adcs  x16, x16, x3
    adcs  x17, x17, x4
    adc   x5,  xzr, xzr
    umulh x1,  x6, x7
    umulh x2,  x6, x8
    umulh x3,  x6, x9
    umulh x4,  x6, x10
    adds  x15, x15, x1
    adcs  x16, x16, x2
    adcs  x17, x17, x3
    adc   x5,  x5,  x4

    // Fold p4..p7 (x15, x16, x17, x5) * 38 into p0..p3 (x11..x14)!
    mov   x6,  #38
    mul   x1,  x15, x6
    mul   x2,  x16, x6
    mul   x3,  x17, x6
    mul   x4,  x5,  x6
    adds  x11, x11, x1
    adcs  x12, x12, x2
    adcs  x13, x13, x3
    adcs  x14, x14, x4
    adc   x7,  xzr, xzr
    umulh x1,  x15, x6
    umulh x2,  x16, x6
    umulh x3,  x17, x6
    umulh x4,  x5,  x6
    adds  x12, x12, x1
    adcs  x13, x13, x2
    adcs  x14, x14, x3
    adc   x7,  x7,  x4
    // Fold top carry x7 * 38 (x7 <= 39)
    mul   x1,  x7,  x6
    adds  x11, x11, x1
    adcs  x12, x12, xzr
    adcs  x13, x13, xzr
    adcs  x14, x14, xzr
    csel  x1,  x6,  xzr, cs
    add   x11, x11, x1

    stp   x11, x12, [x0, #0]
    stp   x13, x14, [x0, #16]
    ret

// fe4_sq(x0=out, x1=a) — 100% ZERO-SPILL IN-REGISTER DEDICATED SQUARING (x0..x17 only!)
.p2align 4
fe4_sq:
    // a0..a3 = x3..x6 (x1, x2 free immediately!)
    ldp x3, x4, [x1, #0]
    ldp x5, x6, [x1, #16]
    // 1. 6 off-diagonal cross products -> (x12..x17)
    mul   x12, x3, x4
    umulh x13, x3, x4
    mul   x1,  x3, x5
    umulh x14, x3, x5
    mul   x2,  x3, x6
    umulh x15, x3, x6
    adds  x13, x13, x1
    adcs  x14, x14, x2
    adc   x15, x15, xzr
    mul   x1,  x4, x5
    mul   x2,  x4, x6
    adds  x14, x14, x1
    adcs  x15, x15, x2
    adc   x16, xzr, xzr
    umulh x1,  x4, x5
    umulh x2,  x4, x6
    adds  x15, x15, x1
    adc   x16, x16, x2
    mul   x1,  x5, x6
    umulh x17, x5, x6
    adds  x16, x16, x1
    adc   x17, x17, xzr
    // 2. Double all cross products (x12..x17) << 1 -> (x12..x17, x10)
    adds  x12, x12, x12
    adcs  x13, x13, x13
    adcs  x14, x14, x14
    adcs  x15, x15, x15
    adcs  x16, x16, x16
    adcs  x17, x17, x17
    adc   x10, xzr, xzr
    // 3. Add 4 diagonal squares: a0^2->(x11,x1), a1^2->(x2,x7), a2^2->(x8,x9), a3^2->(x3,x4)
    mul   x11, x3, x3
    umulh x1,  x3, x3
    mul   x2,  x4, x4
    umulh x7,  x4, x4
    mul   x8,  x5, x5
    umulh x9,  x5, x5
    mul   x3,  x6, x6
    umulh x4,  x6, x6
    adds  x12, x12, x1
    adcs  x13, x13, x2
    adcs  x14, x14, x7
    adcs  x15, x15, x8
    adcs  x16, x16, x9
    adcs  x17, x17, x3
    adc   x10, x10, x4
    // 4. Fold p4..p7 (x15, x16, x17, x10) * 38 into p0..p3 (x11..x14)!
    mov   x9,  #38
    mul   x1,  x15, x9
    mul   x2,  x16, x9
    mul   x3,  x17, x9
    mul   x4,  x10, x9
    adds  x11, x11, x1
    adcs  x12, x12, x2
    adcs  x13, x13, x3
    adcs  x14, x14, x4
    adc   x5,  xzr, xzr
    umulh x1,  x15, x9
    umulh x2,  x16, x9
    umulh x3,  x17, x9
    umulh x4,  x10, x9
    adds  x12, x12, x1
    adcs  x13, x13, x2
    adcs  x14, x14, x3
    adc   x5,  x5,  x4
    mul   x1,  x5,  x9
    adds  x11, x11, x1
    adcs  x12, x12, xzr
    adcs  x13, x13, xzr
    adcs  x14, x14, xzr
    csel  x1,  x9,  xzr, cs
    add   x11, x11, x1

    stp   x11, x12, [x0, #0]
    stp   x13, x14, [x0, #16]
    ret

// fe4_mul_a24(x0=out, x1=a) — out = a * 121665 mod 2^255-19
.p2align 4
fe4_mul_a24:
    ldp x3, x4, [x1, #0]
    ldp x5, x6, [x1, #16]
    mov x7, #0xDB41
    movk x7, #0x0001, lsl #16   // 121665 (0x1DB41)
    mul   x8,  x3, x7
    umulh x9,  x3, x7
    mul   x10, x4, x7
    umulh x11, x4, x7
    adds  x10, x10, x9
    adc   x11, x11, xzr
    mul   x12, x5, x7
    umulh x13, x5, x7
    adds  x12, x12, x11
    adc   x13, x13, xzr
    mul   x14, x6, x7
    umulh x15, x6, x7
    adds  x14, x14, x13
    adc   x15, x15, xzr
    mov   x7, #38
    mul   x15, x15, x7
    adds  x8,  x8, x15
    adcs  x10, x10, xzr
    adcs  x12, x12, xzr
    adcs  x14, x14, xzr
    csel  x15, x7,  xzr, cs
    add   x8,  x8, x15
    stp   x8, x10, [x0, #0]
    stp   x12, x14, [x0, #16]
    ret

// fe4_freeze(x0=out, x1=a) — canonicalize into [0, 2^255 - 19)
fe4_freeze:
    ldp x2, x3, [x1, #0]
    ldp x4, x5, [x1, #16]
    // First reduce bit 255: top = x5 >> 63; x5 &= (2^63-1); add top*19
    lsr x6, x5, #63
    and x5, x5, #0x7fffffffffffffff
    mov x7, #19
    mul x6, x6, x7
    adds x2, x2, x6
    adcs x3, x3, xzr
    adcs x4, x4, xzr
    adc  x5, x5, xzr
    // Conditional subtract p = 2^255 - 19: compute t = a + 19; if bit 63 of t[3] is 1, select (t - 2^255)!
    adds x8, x2, #19
    adcs x9, x3, xzr
    adcs x10, x4, xzr
    adc  x11, x5, xzr
    tst  x11, #0x8000000000000000
    and  x11, x11, #0x7fffffffffffffff
    csel x2, x8, x2, ne
    csel x3, x9, x3, ne
    csel x4, x10, x4, ne
    csel x5, x11, x5, ne
    stp  x2, x3, [x0, #0]
    stp  x4, x5, [x0, #16]
    ret

// fe4_sq_n(x0=out, x1=in, x2=count) — 100% ZERO-SPILL IN-REGISTER repeated squaring (x0..x17 only!)
fe4_sq_n:
    ldp x3, x4, [x1, #0]
    ldp x5, x6, [x1, #16]
    mov x9, #38
.p2align 4
1:  mul   x12, x3, x4
    umulh x13, x3, x4
    mul   x1,  x3, x5
    umulh x14, x3, x5
    mul   x7,  x3, x6
    umulh x15, x3, x6
    adds  x13, x13, x1
    adcs  x14, x14, x7
    adc   x15, x15, xzr
    mul   x1,  x4, x5
    mul   x7,  x4, x6
    adds  x14, x14, x1
    adcs  x15, x15, x7
    adc   x16, xzr, xzr
    umulh x1,  x4, x5
    umulh x7,  x4, x6
    adds  x15, x15, x1
    adc   x16, x16, x7
    mul   x1,  x5, x6
    umulh x17, x5, x6
    adds  x16, x16, x1
    adc   x17, x17, xzr
    adds  x12, x12, x12
    adcs  x13, x13, x13
    adcs  x14, x14, x14
    adcs  x15, x15, x15
    adcs  x16, x16, x16
    adcs  x17, x17, x17
    adc   x10, xzr, xzr
    mul   x11, x3, x3
    umulh x1,  x3, x3
    mul   x7,  x4, x4
    umulh x8,  x4, x4
    mul   x3,  x5, x5
    umulh x4,  x5, x5
    mul   x5,  x6, x6
    umulh x6,  x6, x6
    adds  x12, x12, x1
    adcs  x13, x13, x7
    adcs  x14, x14, x8
    adcs  x15, x15, x3
    adcs  x16, x16, x4
    adcs  x17, x17, x5
    adc   x10, x10, x6
    mul   x1,  x15, x9
    mul   x7,  x16, x9
    mul   x8,  x17, x9
    mul   x6,  x10, x9
    adds  x3,  x11, x1
    adcs  x4,  x12, x7
    adcs  x5,  x13, x8
    adcs  x6,  x14, x6
    adc   x11, xzr, xzr
    umulh x1,  x15, x9
    umulh x7,  x16, x9
    umulh x8,  x17, x9
    umulh x12, x10, x9
    adds  x4,  x4,  x1
    adcs  x5,  x5,  x7
    adcs  x6,  x6,  x8
    adc   x11, x11, x12
    mul   x1,  x11, x9
    adds  x3,  x3,  x1
    adcs  x4,  x4,  xzr
    adcs  x5,  x5,  xzr
    adcs  x6,  x6,  xzr
    csel  x1,  x9,  xzr, cs
    add   x3,  x3,  x1
    subs  x2,  x2,  #1
    b.ne  1b
    stp   x3,  x4,  [x0, #0]
    stp   x5,  x6,  [x0, #16]
    ret

// fe4_inv(x0=out, x1=z) — RFC 7748 Optimal Addition Chain (ONLY 11 muls + 254 sqs!)
fe4_inv:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    // [sp+32..63]:  t0
    // [sp+64..95]:  t1
    // [sp+96..127]: t2
    // [sp+128..159]:t3
    // [sp+160..191]:z_copy
    mov x23, x0                 // out
    ldp x9, x10, [x1, #0]
    ldp x11, x12, [x1, #16]
    stp x9, x10, [sp, #160]
    stp x11, x12, [sp, #176]

    add x0, sp, #32             // t0 = z^2
    add x1, sp, #160
    bl fe4_sq
    add x0, sp, #64             // t1 = t0^4 = z^8
    add x1, sp, #32
    mov x2, #2
    bl fe4_sq_n
    add x0, sp, #64             // t1 = z^9
    add x1, sp, #64
    add x2, sp, #160
    bl fe4_mul
    add x0, sp, #32             // t0 = z^11
    add x1, sp, #64
    add x2, sp, #32
    bl fe4_mul
    add x0, sp, #96             // t2 = z^22
    add x1, sp, #32
    bl fe4_sq
    add x0, sp, #64             // t1 = z^(2^5 - 1)
    add x1, sp, #96
    add x2, sp, #64
    bl fe4_mul
    add x0, sp, #96             // t2 = t1^(2^5)
    add x1, sp, #64
    mov x2, #5
    bl fe4_sq_n
    add x0, sp, #64             // t1 = z^(2^10 - 1)
    add x1, sp, #96
    add x2, sp, #64
    bl fe4_mul
    add x0, sp, #96             // t2 = t1^(2^10)
    add x1, sp, #64
    mov x2, #10
    bl fe4_sq_n
    add x0, sp, #96             // t2 = z^(2^20 - 1)
    add x1, sp, #96
    add x2, sp, #64
    bl fe4_mul
    add x0, sp, #128            // t3 = t2^(2^20)
    add x1, sp, #96
    mov x2, #20
    bl fe4_sq_n
    add x0, sp, #96             // t2 = z^(2^40 - 1)
    add x1, sp, #128
    add x2, sp, #96
    bl fe4_mul
    add x0, sp, #96             // t2 = t2^(2^10)
    add x1, sp, #96
    mov x2, #10
    bl fe4_sq_n
    add x0, sp, #64             // t1 = z^(2^50 - 1)
    add x1, sp, #96
    add x2, sp, #64
    bl fe4_mul
    add x0, sp, #96             // t2 = t1^(2^50)
    add x1, sp, #64
    mov x2, #50
    bl fe4_sq_n
    add x0, sp, #96             // t2 = z^(2^100 - 1)
    add x1, sp, #96
    add x2, sp, #64
    bl fe4_mul
    add x0, sp, #128            // t3 = t2^(2^100)
    add x1, sp, #96
    mov x2, #100
    bl fe4_sq_n
    add x0, sp, #96             // t2 = z^(2^200 - 1)
    add x1, sp, #128
    add x2, sp, #96
    bl fe4_mul
    add x0, sp, #96             // t2 = t2^(2^50)
    add x1, sp, #96
    mov x2, #50
    bl fe4_sq_n
    add x0, sp, #64             // t1 = z^(2^250 - 1)
    add x1, sp, #96
    add x2, sp, #64
    bl fe4_mul
    add x0, sp, #64             // t1 = t1^(2^5)
    add x1, sp, #64
    mov x2, #5
    bl fe4_sq_n
    add x0, sp, #64             // t1 = t1 * z^11 = z^(2^255 - 21)
    add x1, sp, #64
    add x2, sp, #32
    bl fe4_mul
    mov x0, x23
    add x1, sp, #64
    bl fe4_freeze
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// ============================================================================
// 1b. Constant-Time 6-Stripe Signed Fixed-Base Comb X25519 Public Keygen
//     ONLY 42 Edwards doublings + 44 mixed Niels additions + in-register addition-chain inv!
// ============================================================================
.p2align 4
.Lx25519_comb6:
    .quad 0x70d63982637d7c8e, 0x78323c8e906d8901, 0xee1fe0bcff61aa5f, 0x6fcb005373d11355
    .quad 0xd4d7f299aada6f9f, 0x80dc1621caf03652, 0xfc22fce6761efe18, 0x70eb7daaa56df1b9
    .quad 0x78f44d38ca0b5717, 0x3f7ac22eb794936e, 0x6a023aa8aa45f3cc, 0x52087fb03874b680
    .quad 0x73a3ef10e5345ef4, 0xd1760fba3e2967d2, 0x4c2e095075b26b18, 0x318cd0ef5d113255
    .quad 0x834783a0d9ae2c44, 0x8f7e80f871b9b90f, 0x4ab046283f3bedeb, 0x44127330bb853fd7
    .quad 0x05f460e31ddfbfd3, 0x2624a4a15cb68941, 0x269d8fd817911ffc, 0x77969a5de3d60c8d
    .quad 0xa5b97a645a1c069f, 0x25133f2f70d82b78, 0x7e4ff15f44f57d8f, 0x226fe15c11f2a1b1
    .quad 0x6ae92d5e82fb13aa, 0xe77d940428ad6926, 0x1cc6173e984832c7, 0x7b7ce9d06ef32760
    .quad 0xbbd5947c543bcdc7, 0xd3f588894b2f0811, 0x1b20631e1bd61046, 0x5d1f3dd0eb9654ba
    .quad 0xf15f301911b23ca1, 0x79cf31086e44471f, 0x55f30f4e5e1e1362, 0x6c9672266e8bd300
    .quad 0x881f63fbb2b8cb4e, 0x2505e08a5bdb8822, 0x75ae1515715de5ed, 0x74976910ed5d03e5
    .quad 0xbd88c83a3476e4f5, 0x762937173deb12b6, 0x1d57f16c36abed93, 0x030ab8950d93be4e
    .quad 0xdf7781c43e5f6b4a, 0xa2afdc9ea34a77ed, 0xaa33a48d5d633048, 0x29688a6c5b7af13d
    .quad 0x7cf78445e523465b, 0xc6ad2d4deeb4b2c2, 0x2e74fe6b062278e2, 0x48c4358e37a89744
    .quad 0x8aeba4c5119495ba, 0x42af0fe23f694cc0, 0x8cce3d81f9081a30, 0x335c5fabf36a8621
    .quad 0xd696b8b15449f640, 0x1294cd3fe788ed5e, 0x57ccdafae340757f, 0x49a343884ed8b454
    .quad 0x69a0aa43d981b29b, 0x5ca778354b2f3123, 0xe09a8220444f7c2b, 0x6af3243b7242c253
    .quad 0x6224612844be48a0, 0xf1c4c8aa16821e31, 0x31329ffa4951b4ff, 0x350ffa7a03b648da
    .quad 0xd40a2d3b959415a6, 0x7a07584f47ff8630, 0x69cde63863b808e5, 0x1fe0371f0f110b01
    .quad 0xc02b02dd54fde072, 0xef87348260fbbd82, 0xec880377adb70314, 0x5322b38d7e3b2cf8
    .quad 0x4bf913e0aa9fa6e9, 0xf036f73360decddf, 0x0f2493871dbefeee, 0x581863668148fecf
    .quad 0x4724ae743e4f90a5, 0x3cb22b87e3ff35d9, 0xe8653468b9142a59, 0x4733afc817299388
    .quad 0xe51a2527e5151883, 0x3dea8def8a14f328, 0x0441c0a829fb6553, 0x69d0205597217e42
    .quad 0x37e4e95ff0463202, 0x71a4a1f07db0c7e8, 0xfc3bc01ca5c38f88, 0x66d4a465cf89fd26
    .quad 0x85be2b1b1e2c51a8, 0x313f74f052823e25, 0xdbe24891a85e5b5b, 0x4430533c83fd7287
    .quad 0xa067de4186626c8e, 0x6bf13c12ef1d214c, 0x0a3085f13839e332, 0x75ea0510a43643ff
    .quad 0x0be353c72908fc9d, 0x906ada67b656ef63, 0x506e759339357ae1, 0x3071ac393da93daa
    .quad 0x09bd15454bba05db, 0xf2706bf07af54888, 0x622ed64965882a9d, 0x4dac752e43f3cd15
    .quad 0x0aa58a8f941b4707, 0x2867ac5b6ef34e73, 0x0a78701cba44bc82, 0x6e4ae4125eaa4e07
    .quad 0x15541ca0e1780714, 0xdfb76d21fe58604b, 0x5a2ce05ab0cf2d9d, 0x07c4f18ebaef5fb2
    .quad 0x85f76bc5cbef829e, 0xfecd78ea8c18b228, 0x250aae0a5fac1f84, 0x45f2bab00cec5b08
    .quad 0xa8679cac5c92bdb0, 0x78f655a0a5e3677a, 0x75e03f0d0f5173c0, 0x388aea7df5e23774
    .quad 0xe5c153eef6f0b510, 0x1f90cc7ee8644308, 0x5e640fcbba86f122, 0x5928def312a7b949
    .quad 0xd5d615345e5437fd, 0xe6e0d77c1462b40f, 0xd6ce7a0e8080285f, 0x4dce0da6f92146cc
    .quad 0x19d58e12a957212f, 0x1344c6a4a8ad2944, 0xcd146f3684351525, 0x7844a5447971dbab
    .quad 0x1c4698b15b8bedec, 0x7fc40d4ad6252f6f, 0x7720a22820710e29, 0x4c493e3cf8e3ccbb
    .quad 0x352dd4059c21ea3d, 0xf1d20df84a8c8d1e, 0xafd7d91866c16160, 0x3ca4f9623ffc7c23
    .quad 0x3f1281cb7700416c, 0xacc30a6c3dc7f0fa, 0x3b8bd8b59b39955c, 0x733f49a0e1bdd234
    .quad 0x0e23f3e84ceaff45, 0xd0eab9f84a347f19, 0x4a5e1883261aa8e7, 0x6c6bfe2ddbb8c9f3
    .quad 0x761a0c6a48ac1118, 0xce3c985eadd7d035, 0x726f91d23e0d9b2d, 0x28dfa5b77403f86e
    .quad 0x4c3b94bc9d2956aa, 0x7e86821e43731e9b, 0x3cab7c07ae5ec8c1, 0x7028323992725fa1
    .quad 0x4662fc05f07a8972, 0x2222b819d27a4cd1, 0x49b724a43797aaf5, 0x0bcb685f3551cbf0
    .quad 0x5b334e43385d9f04, 0x30381ad670bb5e7b, 0x4552ceea5e62f989, 0x5193bf372e373797
    .quad 0x0686c9dff65edac8, 0xebf61f5296ea46b2, 0x49f2a9d23a700c7e, 0x6d2ae3db0412eee4
    .quad 0xc35d1686c56c4404, 0xebc7fc0b1db81c32, 0x28fbf7d4f20c574d, 0x6fe8b59b86421f68
    .quad 0xc444a06e31527c00, 0xabdf3322852a1815, 0x71efc9a6e20e3d09, 0x1a219b9f017351cb
    .quad 0x9c443d1f060e958b, 0x67bb0cb5fa34fe18, 0x4c751e5b12d60f84, 0x24023e678c46d0f0
    .quad 0x7009d1d6e7565d71, 0x6fc1b74a820419c2, 0x9f27eae8dd2dd7aa, 0x6ae93c0041cea20a
    .quad 0xe7a563ff4730d0fb, 0xfabeb40e0094482b, 0xd766ec2ce95ee0df, 0x7f068df4432b28fa
    .quad 0xe3585f8051415fe5, 0x942b73ffc18160bc, 0x705962cafd4005d4, 0x661ae7a8917df48c
    .quad 0x968c1a052187f748, 0x887be6836b36d36c, 0x3583dc6832beb218, 0x428a381350a2510d
    .quad 0x6f112fc79164a620, 0x9a73aa63eedf4b65, 0x5cb8e63f9b928603, 0x4ee49bbd5450ef50
    .quad 0x7410cde690dec84d, 0xf98766af3ab9a22c, 0xea842e47558b7f24, 0x1bf85139df174a18
    .quad 0xa0972ea3738605e6, 0x8e036cbed4200226, 0x2d2657ad1440768a, 0x14a50b299445c01c
    .quad 0xb390936aec1ce962, 0x097c9f580cf45abc, 0xa13231829564c996, 0x6bd2cc05c4e91f01
    .quad 0x50b527696eb45b0b, 0xaea9bb6a263f6a5a, 0xc892b5339e77721e, 0x56882fc499767c95
    .quad 0x1eeae801a63b515d, 0x5ed1ac0a884caf3e, 0xaece0e1809d58d0f, 0x17a29272bb99b376
    .quad 0x3cfcf58bde25218e, 0x702ad02030a4e1b2, 0x1871c92b48835c53, 0x6fbdb4d6e785d1a5
    .quad 0x365213ad95c4e283, 0x1280131179bffed5, 0xb6260859523d6146, 0x50b4a3ac91e48dbd
    .quad 0xda8f4b942f3bdedf, 0xc2ee25a290b32dc3, 0x466ee95a17288d8c, 0x360da2f6e12a44c5
    .quad 0x9d49f31077eafd40, 0x3f254199a2728856, 0x7de409d4c0681c83, 0x0b8c8ed92a7d8b25
    .quad 0x14a2cedde7c67f78, 0xa3f8088e788b9a11, 0xaf8d50bdbf30cca6, 0x2b52f07290b046aa
    .quad 0xdb9b18571bc49723, 0xb110bf8d8773f24b, 0x14c182fa0581ea06, 0x54292ab2ff6b67be
    .quad 0x385bf8531dd79a04, 0x222f5326a95e8904, 0x64179b1452b99550, 0x7b7e0caf40aa701f
    .quad 0xf52e4794494804ea, 0x78fec70566ef7317, 0x119b1daac768e16f, 0x0dbe14d881e377e3
    .quad 0x1551bb49eb562245, 0xb696a375344147c7, 0x735012ce1a3baa3b, 0x1154dae5ecc2c1b7
    .quad 0xd1a75d3845d2f187, 0xc9841c2f57aa8763, 0x0f8b3b7df3f39c47, 0x64dad6145354362d
    .quad 0x15652146ae24d909, 0x8efcb8db359d04ff, 0xf851df405b3ed7d5, 0x5d666f67cbb15d4d
    .quad 0xd3545b7a7de24ceb, 0x70f1056af7df1766, 0x924de48cacd94e4d, 0x00326a7673aced86
    .quad 0x8ceba7ddda65ffba, 0xa44dd19f2dc0f599, 0xbf87197fae50378e, 0x0e1c4627cd7cacf2
    .quad 0xe9569e2dad470dc4, 0xa8b0fb0eae170d99, 0xf8e4df2ac69dbc0d, 0x55f076e65314a534
    .quad 0x9f06e123ff43ade0, 0x465e91e748ed7288, 0xd01919f35d4cf69d, 0x11fc268a9cfcc70b
    .quad 0x23fb50698a23fe06, 0x28172f1ee81d46a0, 0x51ed4105c3d6c7cb, 0x1d5dda8cec3fbe13
    .quad 0xe4cd925847607376, 0xfb38998b7a61d795, 0x658612442d9b7cea, 0x61a5c1c60d1ce664
    .quad 0x2e7c4ef753827371, 0x2f911aa38fa772a2, 0x2f9f0c70f64b7a17, 0x36b80f5aab7a5150
    .quad 0xb7dbc5784d087809, 0x17d747c80f6a43e0, 0x6b46a01f458ec731, 0x7dcabc96077c479a
    .quad 0xce0a4951bb7c9b83, 0x749e0bf95ffcef1b, 0x9d02ecedabc069f7, 0x251441da1e143b80
    .quad 0x76a79e215c8d95bb, 0x666c3c92110e335f, 0x1b37d02c38e37569, 0x2e236f93ade8764d
    .quad 0x6a4ea80c3035c471, 0xd0ed3c00e8fda451, 0x1c89db86c89a707e, 0x02b54afb87f431c1
    .quad 0x5126346fa0271034, 0xb0a1620e75c4cdd6, 0x83b04a2cbf60a562, 0x701b7b3df2954990
    .quad 0x52c39de38af22535, 0xc6c8b4efebbc16b3, 0x3a8c3a6bba3158f2, 0x3d793b6115129ac0
    .quad 0x7f7f10114f70f5b7, 0x56892f77b556c54a, 0xbbe236125140e0bb, 0x2c8d89a0f4347d68
    .quad 0xfe76cfa49f569e37, 0x4942b5b7f677d670, 0x2282836364eaa78c, 0x258d0c6d605d5b95
    .quad 0x63a6769e4ed5e7c3, 0x730e509ee1f7e19c, 0xdab9c4154b6c7016, 0x6edd7fb398ef72ab
    .quad 0x72740a2572b82a23, 0x0729a7f03d9cb040, 0x3cbb7a30529d6557, 0x38431c6acce16e52
    .quad 0x2aa28f2365b9e7bd, 0x20ed6ea18f0dd51e, 0x702384bc020d5c42, 0x4fbbad53ccaf1228
    .quad 0x7720d3f12745b8df, 0x07c8455460ab8868, 0xfb3d422ef175dc91, 0x47f5d0033c150bb3
    .quad 0x2ae7b595b085de6e, 0x329f9ca71e8915dd, 0x2e3de8cd6c77ede2, 0x6332faceeb4737c0
    .quad 0x5f0e2c999cb2fc8b, 0x3680d4bf3ae140d0, 0x8fc68f43321a8e01, 0x558098e938aa45c5
    .quad 0x3d95fdd7b5fd8a12, 0x4529f90801585153, 0x39bff198931be119, 0x60b202d50a0ed3e0
    .quad 0x87b573165a28e796, 0xfff3d140befc49b4, 0x1f53a4c9ed9023a1, 0x57cffe4f5b57198c
    .quad 0x14e73b137625d484, 0x7a652b75d80eaad0, 0x161887bc41a18df7, 0x6a47d4a928f089bc
    .quad 0xe7a4fee8b07bea9e, 0x3db00879003607fa, 0x1b88b67c300f7aa3, 0x1e939b378c1d651e
    .quad 0x5687d564080bc5bd, 0x5a7d1de7db67f9a1, 0x1796c514201326b8, 0x7d6e15a0e6ce27be
    .quad 0xd4dc828e347ee87b, 0x208c6fa25f58040f, 0x963bd759652783f9, 0x4db882c3b3ac5e90
    .quad 0x2bdef4af9c57acfe, 0x925dbb92737774fa, 0x792b73aa9c53183f, 0x53b6110d8cbd504f
.Lx25519_negB:
    .quad 0x9d103905d740913e, 0xfd399f05d140beb3, 0xa5c18434688f8a09, 0x44fd2f9298f81267
    .quad 0x2fbc93c6f58c3b85, 0xcf932dc6fb8c0e19, 0x270b4898643d42c2, 0x07cf9d3a33d4ba65
    .quad 0x5436edfa78855585, 0xd92617dc33553b61, 0xa5e4823422bca673, 0x10ee849760f39a57
.p2align 2
// Helper .Lcomb6_add_niels (below) adds Niels at [x29+256..351] into R at [x29+128..255].
pe_x25519_public:
    stp x29, x30, [sp, #-496]!
    mov x29, sp
    stp x21, x22, [sp, #16]
    stp x23, x24, [sp, #32]
    stp x25, x26, [sp, #48]
    stp x27, x28, [sp, #64]
    // Stack layout:
    //   [sp+80..119]:  C[40] = (clamped_e >> 1) | (1 << 257)  (33 bytes, zero-padded to 40B)
    //   [sp+128..159]: R.X
    //   [sp+160..191]: R.Y
    //   [sp+192..223]: R.Z
    //   [sp+224..255]: R.T
    //   [sp+256..351]: selected Niels point (ypx[32], ymx[32], xy2d[32])
    //   [sp+352..383]: tmp0
    //   [sp+384..415]: tmp1
    //   [sp+416..447]: tmp2
    //   [sp+448..479]: tmp3
    mov x23, x0                 // out32
    // Load clamped e, shift right by 1, set bit 257 (byte 32 = 0x02)!
    ldp x9, x10, [x1, #0]
    ldp x11, x12, [x1, #16]
    and x9, x9, #~7
    and x12, x12, #0x7fffffffffffffff
    orr x12, x12, #0x4000000000000000
    // C = (e >> 1) | (1 << 257):
    lsr x9, x9, #1
    orr x9, x9, x10, lsl #63
    lsr x10, x10, #1
    orr x10, x10, x11, lsl #63
    lsr x11, x11, #1
    orr x11, x11, x12, lsl #63
    lsr x12, x12, #1
    stp x9, x10, [sp, #80]
    stp x11, x12, [sp, #96]
    mov x9, #2                  // bit 257 (bit 1 of byte 32)!
    str x9, [sp, #112]

    // R = identity (0, 1, 1, 0)
    movi v0.16b, #0
    stp q0, q0, [sp, #128]      // X = 0
    stp q0, q0, [sp, #160]      // Y = 1
    stp q0, q0, [sp, #192]      // Z = 1
    stp q0, q0, [sp, #224]      // T = 0
    mov x9, #1
    str x9, [sp, #160]
    str x9, [sp, #192]

    adr x28, .Lx25519_comb6
    mov x21, #42                // i = 42 downto 0 (43 iterations!)

.Lcomb6_loop:
    cmp x21, #42
    b.eq .Lcomb6_sel
    // Edwards doubling R = 2*R
    add x0, sp, #352
    add x1, sp, #128
    bl fe4_sq                   // A = X^2
    add x0, sp, #384
    add x1, sp, #160
    bl fe4_sq                   // B = Y^2
    add x0, sp, #416
    add x1, sp, #192
    bl fe4_sq                   // Z^2
    add x0, sp, #416
    add x1, sp, #416
    add x2, sp, #416
    bl fe4_add                  // C = 2*Z^2
    add x0, sp, #448
    add x1, sp, #128
    add x2, sp, #160
    bl fe4_add                  // X+Y
    add x0, sp, #448
    add x1, sp, #448
    bl fe4_sq                   // (X+Y)^2
    add x0, sp, #192            // H = A+B, G = A-B in one pass
    add x1, sp, #352
    add x2, sp, #352
    add x3, sp, #384
    bl fe4_add_sub
    add x0, sp, #224            // E = H - (X+Y)^2
    add x1, sp, #192
    add x2, sp, #448
    bl fe4_sub
    add x0, sp, #384            // F = C + G
    add x1, sp, #416
    add x2, sp, #352
    bl fe4_add
    add x0, sp, #128            // R.X = E * F
    add x1, sp, #224
    add x2, sp, #384
    bl fe4_mul
    add x0, sp, #160            // R.Y = G * H
    add x1, sp, #352
    add x2, sp, #192
    bl fe4_mul
    add x0, sp, #224            // R.T = E * H
    add x1, sp, #224
    add x2, sp, #192
    bl fe4_mul
    add x0, sp, #192            // R.Z = F * G
    add x1, sp, #384
    add x2, sp, #352
    bl fe4_mul

.Lcomb6_sel:
    // Extract 6 bits at i + 43*{0,1,2,3,4,5} from C at [sp+80]
    add x10, sp, #80
    lsr x9, x21, #3
    ldrb w11, [x10, x9]
    and x12, x21, #7
    lsr w11, w11, w12
    and w22, w11, #1
    add x13, x21, #43
    lsr x9, x13, #3
    ldrb w11, [x10, x9]
    and x12, x13, #7
    lsr w11, w11, w12
    and w11, w11, #1
    orr w22, w22, w11, lsl #1
    add x13, x21, #86
    lsr x9, x13, #3
    ldrb w11, [x10, x9]
    and x12, x13, #7
    lsr w11, w11, w12
    and w11, w11, #1
    orr w22, w22, w11, lsl #2
    add x13, x21, #129
    lsr x9, x13, #3
    ldrb w11, [x10, x9]
    and x12, x13, #7
    lsr w11, w11, w12
    and w11, w11, #1
    orr w22, w22, w11, lsl #3
    add x13, x21, #172
    lsr x9, x13, #3
    ldrb w11, [x10, x9]
    and x12, x13, #7
    lsr w11, w11, w12
    and w11, w11, #1
    orr w22, w22, w11, lsl #4
    add x13, x21, #215
    lsr x9, x13, #3
    ldrb w11, [x10, x9]
    and x12, x13, #7
    lsr w11, w11, w12
    and w24, w11, #1            // sign_bit: 1 => +, 0 => -
    // neg = 1 - sign_bit; if neg==1, idx ^= 31
    eor w24, w24, #1            // w24 = neg (0 or 1)
    neg w9, w24                 // 0 or -1
    and w9, w9, #31
    eor w22, w22, w9            // idx = 0..31

    // Constant-time 2x-unrolled pure NEON scan over 32 entries (2 x 96B = 192B/iter = 16 iters)
    dup  v23.4s, w22
    movi v24.4s, #0
    movi v25.4s, #1
    movi v26.4s, #2
    movi v0.16b, #0
    movi v1.16b, #0
    movi v2.16b, #0
    movi v3.16b, #0
    movi v4.16b, #0
    movi v5.16b, #0
    mov x9, x28
    mov w10, #16
.p2align 4
.Lcomb6_scan:
    cmeq v16.4s, v24.4s, v23.4s
    add  v27.4s, v24.4s, v25.4s
    cmeq v28.4s, v27.4s, v23.4s
    add  v24.4s, v24.4s, v26.4s
    ldp  q17, q18, [x9, #0]
    ldp  q19, q20, [x9, #32]
    ldp  q21, q22, [x9, #64]
    ldp  q6,  q7,  [x9, #96]
    ldp  q29, q30, [x9, #128]
    ldp  q31, q27, [x9, #160]
    add  x9, x9, #192
    bit  v0.16b, v17.16b, v16.16b
    bit  v1.16b, v18.16b, v16.16b
    bit  v2.16b, v19.16b, v16.16b
    bit  v3.16b, v20.16b, v16.16b
    bit  v4.16b, v21.16b, v16.16b
    bit  v5.16b, v22.16b, v16.16b
    bit  v0.16b, v6.16b,  v28.16b
    bit  v1.16b, v7.16b,  v28.16b
    bit  v2.16b, v29.16b, v28.16b
    bit  v3.16b, v30.16b, v28.16b
    bit  v4.16b, v31.16b, v28.16b
    bit  v5.16b, v27.16b, v28.16b
    subs w10, w10, #1
    b.ne .Lcomb6_scan

    // Conditional negate Niels if w24 == 1: swap(ypx, ymx) in NEON, negate xy2d in GPR without umov!
    neg  w9, w24
    dup  v16.4s, w9
    mov  v17.16b, v0.16b
    mov  v18.16b, v1.16b
    bit  v0.16b, v2.16b,  v16.16b
    bit  v1.16b, v3.16b,  v16.16b
    bit  v2.16b, v17.16b, v16.16b
    bit  v3.16b, v18.16b, v16.16b
    stp  q0, q1, [sp, #256]     // ypx
    stp  q2, q3, [sp, #288]     // ymx
    stp  q4, q5, [sp, #320]     // xy2d
    // Constant-time conditional negate xy2d: 2p - xy2d if w24 != 0
    ldp  x3, x4, [sp, #320]
    ldp  x5, x6, [sp, #336]
    mov  x12, #-38              // 2p = 2^256 - 38 (never borrows for xy2d < p)
    mov  x13, #-1
    subs x7,  x12, x3
    sbcs x8,  x13, x4
    sbcs x9,  x13, x5
    sbc  x10, x13, x6
    cmp  w24, #0
    csel x3,  x7,  x3, ne
    csel x4,  x8,  x4, ne
    csel x5,  x9,  x5, ne
    csel x6,  x10, x6, ne
    stp  x3,  x4,  [sp, #320]
    stp  x5,  x6,  [sp, #336]

    // Mixed Niels Addition R = R + [sp+256..351]
    bl .Lcomb6_add_niels

    subs x21, x21, #1
    b.ge .Lcomb6_loop

    // Subtract +1 offset: copy negB into [sp+256..351] and add!
    adr x9, .Lx25519_negB
    ldp q0, q1, [x9, #0]
    ldp q2, q3, [x9, #32]
    ldp q4, q5, [x9, #64]
    stp q0, q1, [sp, #256]
    stp q2, q3, [sp, #288]
    stp q4, q5, [sp, #320]
    bl .Lcomb6_add_niels

    // Convert Edwards (Y, Z) -> Montgomery u = (Z + Y) * inv(Z - Y) mod p!
    add x0, sp, #352            // Z + Y
    add x1, sp, #384            // Z - Y
    add x2, sp, #192
    add x3, sp, #160
    bl fe4_add_sub
    add x0, sp, #384            // inv(Z - Y)
    add x1, sp, #384
    bl fe4_inv
    add x0, sp, #352            // u = (Z+Y) * inv(Z-Y)
    add x1, sp, #352
    add x2, sp, #384
    bl fe4_mul
    mov x0, x23
    add x1, sp, #352
    bl fe4_freeze

    mov x0, #32
    ldp x27, x28, [sp, #64]
    ldp x25, x26, [sp, #48]
    ldp x23, x24, [sp, #32]
    ldp x21, x22, [sp, #16]
    ldp x29, x30, [sp], #496
    ret

// .Lcomb6_add_niels: uses x29 (= caller sp of pe_x25519_public!)
.p2align 4
.Lcomb6_add_niels:
    stp x29, x30, [sp, #-16]!
    // Note: caller frame is in x29!
    add x0, x29, #384           // Y+X
    add x1, x29, #352           // Y-X
    add x2, x29, #160
    add x3, x29, #128
    bl fe4_add_sub
    add x0, x29, #352           // A = (Y-X)*ymx
    add x1, x29, #352
    add x2, x29, #288
    bl fe4_mul
    add x0, x29, #384           // B = (Y+X)*ypx
    add x1, x29, #384
    add x2, x29, #256
    bl fe4_mul
    add x0, x29, #416           // C = T*xy2d
    add x1, x29, #224
    add x2, x29, #320
    bl fe4_mul
    add x0, x29, #448           // D = 2*Z
    add x1, x29, #192
    add x2, x29, #192
    bl fe4_add
    add x0, x29, #160           // H = B + A
    add x1, x29, #128           // E = B - A
    add x2, x29, #384
    add x3, x29, #352
    bl fe4_add_sub
    add x0, x29, #384           // G = D + C
    add x1, x29, #352           // F = D - C
    add x2, x29, #448
    add x3, x29, #416
    bl fe4_add_sub
    add x0, x29, #224           // R.T = E * H
    add x1, x29, #128
    add x2, x29, #160
    bl fe4_mul
    add x0, x29, #128           // R.X = E * F
    add x1, x29, #128
    add x2, x29, #352
    bl fe4_mul
    add x0, x29, #160           // R.Y = G * H
    add x1, x29, #384
    add x2, x29, #160
    bl fe4_mul
    add x0, x29, #192           // R.Z = F * G
    add x1, x29, #352
    add x2, x29, #384
    bl fe4_mul
    ldp x29, x30, [sp], #16
    ret

// ============================================================================
// 2. X25519 (RFC 7748): pe_x25519_raw(x0=out32, x1=scalar32, x2=u32) -> x0=32 or -1
// ============================================================================
pe_x25519_raw:
    stp x29, x30, [sp, #-368]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // Stack layout:
    //   [sp+64..95]:   e[32] (clamped scalar)
    //   [sp+96..127]:  x1 (u)
    //   [sp+128..159]: x2
    //   [sp+160..191]: z2
    //   [sp+192..223]: x3
    //   [sp+224..255]: z3
    //   [sp+256..287]: A (tmp0)
    //   [sp+288..319]: B (tmp1)
    //   [sp+320..351]: C (tmp2)
    mov x23, x0                 // out32
    add x0, sp, #64
    mov x24, x2                 // save u32
    mov x2, #32
    bl pe_memcpy
    // Clamp e: e[0] &= 248, e[31] = (e[31] & 127) | 64
    ldrb w9, [sp, #64]
    and w9, w9, #248
    strb w9, [sp, #64]
    ldrb w9, [sp, #95]
    and w9, w9, #127
    orr w9, w9, #64
    strb w9, [sp, #95]

    // Copy u into x1 & clear top bit of byte 31
    add x0, sp, #96
    mov x1, x24
    mov x2, #32
    bl pe_memcpy
    ldrb w9, [sp, #127]
    and w9, w9, #127
    strb w9, [sp, #127]

    // x2 = 1, z2 = 0, x3 = x1, z3 = 1
    mov x9, #1
    stp x9, xzr, [sp, #128]
    stp xzr, xzr, [sp, #144]
    stp xzr, xzr, [sp, #160]
    stp xzr, xzr, [sp, #176]
    add x0, sp, #192
    add x1, sp, #96
    mov x2, #32
    bl pe_memcpy
    mov x9, #1
    stp x9, xzr, [sp, #224]
    stp xzr, xzr, [sp, #240]

    mov x25, #0                 // swap = 0
    mov x26, #254               // t = 254 downto 0
.Lx25_loop:
    lsr x9, x26, #3
    add x10, sp, #64
    ldrb w11, [x10, x9]
    and x12, x26, #7
    lsr w11, w11, w12
    and x27, x11, #1            // kt
    eor x25, x25, x27           // swap ^= kt
    // Inline constant-time GPR swap of (x2,z2) [sp+128..191] with (x3,z3) [sp+192..255]
    neg x9, x25
    .irp sw_off, 0,16,32,48
    ldp x3, x4, [sp, #(128 + \sw_off)]
    ldp x5, x6, [sp, #(192 + \sw_off)]
    eor x7, x3, x5
    and x7, x7, x9
    eor x3, x3, x7
    eor x5, x5, x7
    eor x7, x4, x6
    and x7, x7, x9
    eor x4, x4, x7
    eor x6, x6, x7
    stp x3, x4, [sp, #(128 + \sw_off)]
    stp x5, x6, [sp, #(192 + \sw_off)]
    .endr
    mov x25, x27

    // RFC 7748 ladder step:
    add x0, sp, #256            // A = x2+z2
    add x1, sp, #288            // B = x2-z2
    add x2, sp, #128
    add x3, sp, #160
    bl fe4_add_sub
    add x0, sp, #320            // C = x3+z3
    add x1, sp, #224            // z3 <- D = x3-z3
    add x2, sp, #192
    add x3, sp, #224
    bl fe4_add_sub
    add x0, sp, #192
    add x1, sp, #224
    add x2, sp, #256
    bl fe4_mul  // x3 <- DA = D*A
    add x0, sp, #224
    add x1, sp, #320
    add x2, sp, #288
    bl fe4_mul  // z3 <- CB = C*B
    add x0, sp, #256
    add x1, sp, #256
    bl fe4_sq  // A <- AA
    add x0, sp, #288
    add x1, sp, #288
    bl fe4_sq  // B <- BB
    add x0, sp, #128
    add x1, sp, #256
    add x2, sp, #288
    bl fe4_mul  // x2 = AA*BB
    add x0, sp, #320
    add x1, sp, #256
    add x2, sp, #288
    bl fe4_sub  // C <- E = AA-BB
    add x0, sp, #288
    add x1, sp, #320
    bl fe4_mul_a24  // B <- a24*E
    add x0, sp, #256
    add x1, sp, #256
    add x2, sp, #288
    bl fe4_add  // A <- AA + a24*E
    add x0, sp, #160
    add x1, sp, #320
    add x2, sp, #256
    bl fe4_mul  // z2 = E*(AA+a24*E)
    add x0, sp, #256            // A <- DA+CB
    add x1, sp, #288            // B <- DA-CB
    add x2, sp, #192
    add x3, sp, #224
    bl fe4_add_sub
    add x0, sp, #192
    add x1, sp, #256
    bl fe4_sq  // x3 = (DA+CB)^2
    add x0, sp, #288
    add x1, sp, #288
    bl fe4_sq  // B = (DA-CB)^2
    add x0, sp, #224
    add x1, sp, #96
    add x2, sp, #288
    bl fe4_mul  // z3 = x1*(DA-CB)^2

    subs x26, x26, #1
    b.ge .Lx25_loop

    add x0, sp, #128
    add x1, sp, #192
    mov x2, x25
    bl fe4_cswap
    add x0, sp, #160
    add x1, sp, #224
    mov x2, x25
    bl fe4_cswap

    // out = freeze(x2 * z2^-1)
    add x0, sp, #256
    add x1, sp, #160
    bl fe4_inv
    add x0, sp, #128
    add x1, sp, #128
    add x2, sp, #256
    bl fe4_mul
    mov x0, x23
    add x1, sp, #128
    bl fe4_freeze

    // Reject all-zero low-order shared secret!
    ldp x9, x10, [x23, #0]
    ldp x11, x12, [x23, #16]
    orr x9, x9, x10
    orr x11, x11, x12
    orr x9, x9, x11
    mov x0, #32
    mov x10, #-1
    cmp x9, #0
    csel x0, x10, x0, eq

    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #368
    ret

// ============================================================================
// 3. Ed25519 (RFC 8032) & P-256 (secp256r1) — Pure ARM64 Assembly
// ============================================================================
// Twisted Edwards point (128B): X(+0), Y(+32), Z(+64), T(+96)
.p2align 4
.Led_d:
    .quad 0x75eb4dca135978a3, 0x00700a4d4141d8ab, 0x8cc740797779e898, 0x52036cee2b6ffe73
.Led_d2:
    .quad 0xebd69b9426b2f159, 0x00e0149a8283b156, 0x198e80f2eef3d130, 0x2406d9dc56dffce7
.Led_i:
    .quad 0xc4ee1b274a0ea0b0, 0x2f431806ad2fe478, 0x2b4d00993dfbd7a7, 0x2b8324804fc1df0b
.Led_bx:
    .quad 0xc9562d608f25d51a, 0x692cc7609525a7b2, 0xc0a4e231fdd6dc5c, 0x216936d3cd6e53fe
.Led_by:
    .quad 0x6666666666666658, 0x6666666666666666, 0x6666666666666666, 0x6666666666666666
.Led_L:
    .quad 0x5812631a5cf5d3ed, 0x14def9dea2f79cd6, 0x0000000000000000, 0x1000000000000000

// ed_add(x0=out128, x1=p128, x2=q128)
ed_add:
    stp x29, x30, [sp, #-352]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    // [sp+48..335]: A(+48), B(+80), C(+112), D(+144), E(+176), F(+208), G(+240), H(+272), t0(+304)
    mov x23, x0
    mov x24, x1
    mov x25, x2
    // A = (p.Y - p.X)*(q.Y - q.X)
    add x0, sp, #304
    add x1, x24, #32
    mov x2, x24
    bl fe4_sub
    add x0, sp, #176
    add x1, x25, #32
    mov x2, x25
    bl fe4_sub
    add x0, sp, #48
    add x1, sp, #304
    add x2, sp, #176
    bl fe4_mul
    // B = (p.Y + p.X)*(q.Y + q.X)
    add x0, sp, #304
    add x1, x24, #32
    mov x2, x24
    bl fe4_add
    add x0, sp, #176
    add x1, x25, #32
    mov x2, x25
    bl fe4_add
    add x0, sp, #80
    add x1, sp, #304
    add x2, sp, #176
    bl fe4_mul
    // C = p.T * q.T * 2d
    add x0, sp, #112
    add x1, x24, #96
    add x2, x25, #96
    bl fe4_mul
    add x0, sp, #112
    add x1, sp, #112
    adr x2, .Led_d2
    bl fe4_mul
    // D = 2 * p.Z * q.Z
    add x0, sp, #144
    add x1, x24, #64
    add x2, x25, #64
    bl fe4_mul
    add x0, sp, #144
    add x1, sp, #144
    add x2, sp, #144
    bl fe4_add
    // E=B-A, F=D-C, G=D+C, H=B+A
    add x0, sp, #176
    add x1, sp, #80
    add x2, sp, #48
    bl fe4_sub
    add x0, sp, #208
    add x1, sp, #144
    add x2, sp, #112
    bl fe4_sub
    add x0, sp, #240
    add x1, sp, #144
    add x2, sp, #112
    bl fe4_add
    add x0, sp, #272
    add x1, sp, #80
    add x2, sp, #48
    bl fe4_add
    // out.X=E*F, out.Y=G*H, out.Z=F*G, out.T=E*H
    mov x0, x23
    add x1, sp, #176
    add x2, sp, #208
    bl fe4_mul
    add x0, x23, #32
    add x1, sp, #240
    add x2, sp, #272
    bl fe4_mul
    add x0, x23, #64
    add x1, sp, #208
    add x2, sp, #240
    bl fe4_mul
    add x0, x23, #96
    add x1, sp, #176
    add x2, sp, #272
    bl fe4_mul
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #352
    ret

// ed_scalarmult(x0=out128, x1=base128, x2=scalar32)
ed_scalarmult:
    stp x29, x30, [sp, #-320]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..191]: acc(128B), [sp+192..319]: cur(128B) (frame = 320B)
    mov x23, x0
    mov x24, x2                 // scalar
    // Copy base into cur [sp+192]
    add x0, sp, #192
    mov x2, #128
    bl pe_memcpy
    // acc = identity (0, 1, 1, 0)
    add x0, sp, #64
    mov w1, #0
    mov x2, #128
    bl pe_memset
    mov x9, #1
    str x9, [sp, #96]           // acc.Y = 1
    str x9, [sp, #128]          // acc.Z = 1

    mov x25, #0                 // bit = 0..255
1:  lsr x9, x25, #3
    ldrb w10, [x24, x9]
    and x11, x25, #7
    lsr w10, w10, w11
    and x26, x10, #1
    cbz x26, 2f
    add x0, sp, #64
    add x1, sp, #64
    add x2, sp, #192
    bl ed_add
2:  add x0, sp, #192
    add x1, sp, #192
    add x2, sp, #192
    bl ed_add
    add x25, x25, #1
    cmp x25, #256
    b.lo 1b

    mov x0, x23
    add x1, sp, #64
    mov x2, #128
    bl pe_memcpy
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #320
    ret

// ed_base_pt(x0=out128)
ed_base_pt:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x23, [sp, #16]
    mov x23, x0
    adr x1, .Led_bx
    mov x2, #32
    bl pe_memcpy
    add x0, x23, #32
    adr x1, .Led_by
    mov x2, #32
    bl pe_memcpy
    add x0, x23, #64
    mov w1, #0
    mov x2, #32
    bl pe_memset
    mov x9, #1
    str x9, [x23, #64]
    add x0, x23, #96
    mov x1, x23
    add x2, x23, #32
    bl fe4_mul
    ldr x23, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ed_encode(x0=out32, x1=pt128)
ed_encode:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    // [sp+32..63]: zi, [sp+64..95]: x, [sp+96..127]: y
    mov x23, x0
    mov x24, x1
    add x0, sp, #32
    add x1, x24, #64
    bl fe4_inv
    add x0, sp, #64
    mov x1, x24
    add x2, sp, #32
    bl fe4_mul
    add x0, sp, #64
    add x1, sp, #64
    bl fe4_freeze
    add x0, sp, #96
    add x1, x24, #32
    add x2, sp, #32
    bl fe4_mul
    mov x0, x23
    add x1, sp, #96
    bl fe4_freeze
    ldrb w9, [sp, #64]
    and w9, w9, #1
    ldrb w10, [x23, #31]
    orr w10, w10, w9, lsl #7
    strb w10, [x23, #31]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ed_sc_reduce(x0=out32, x1=in64) — 512-bit mod L
ed_sc_reduce:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    mov x23, x0
    mov x24, x1
    // [sp+48..87]: r[0..4] (5 x u64 = 40B)
    stp xzr, xzr, [sp, #48]
    stp xzr, xzr, [sp, #64]
    str xzr, [sp, #80]
    adr x14, .Led_L
    ldp x10, x11, [x14, #0]
    ldp x12, x13, [x14, #16]

    mov x3, #511
1:  lsr x4, x3, #3
    ldrb w5, [x24, x4]
    and x6, x3, #7
    lsr w5, w5, w6
    and x5, x5, #1              // carry bit
    ldp x6, x7, [sp, #48]
    ldp x8, x9, [sp, #64]
    ldr x15, [sp, #80]
    // Shift 320-bit [x15:x9:x8:x7:x6] left by 1 + x5
    lsl x15, x15, #1
    orr x15, x15, x9, lsr #63
    lsl x9, x9, #1
    orr x9, x9, x8, lsr #63
    lsl x8, x8, #1
    orr x8, x8, x7, lsr #63
    lsl x7, x7, #1
    orr x7, x7, x6, lsr #63
    lsl x6, x6, #1
    orr x6, x6, x5
    // Trial subtract L: [t4:t3:t2:t1:t0] = r - L
    subs x0, x6, x10
    sbcs x1, x7, x11
    sbcs x2, x8, x12
    sbcs x4, x9, x13
    sbcs x5, x15, xzr
    // If no borrow (C==1), accept trial
    csel x6,  x0, x6,  hs
    csel x7,  x1, x7,  hs
    csel x8,  x2, x8,  hs
    csel x9,  x4, x9,  hs
    csel x15, x5, x15, hs
    stp x6, x7, [sp, #48]
    stp x8, x9, [sp, #64]
    str x15, [sp, #80]
    subs x3, x3, #1
    b.ge 1b

    ldp x6, x7, [sp, #48]
    ldp x8, x9, [sp, #64]
    stp x6, x7, [x23, #0]
    stp x8, x9, [x23, #16]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ed_sc_muladd(x0=out32, x1=a32, x2=b32, x3=c32) — (a*b + c) mod L
ed_sc_muladd:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    mov x23, x0
    mov x24, x3
    stp xzr, xzr, [sp, #48]
    stp xzr, xzr, [sp, #64]
    stp xzr, xzr, [sp, #80]
    stp xzr, xzr, [sp, #96]
    mov x4, #0
1:  ldr x5, [x1, x4, lsl #3]
    mov x6, #0
    mov x7, #0
    add x14, sp, #48
    add x14, x14, x4, lsl #3
2:  ldr x8, [x2, x6, lsl #3]
    mul   x9,  x5, x8
    umulh x10, x5, x8
    ldr   x11, [x14, x6, lsl #3]
    adds  x11, x11, x9
    adc   x10, x10, xzr
    adds  x11, x11, x7
    adc   x7,  x10, xzr
    str   x11, [x14, x6, lsl #3]
    add   x6, x6, #1
    cmp   x6, #4
    b.lo  2b
    str   x7, [x14, #32]
    add   x4, x4, #1
    cmp   x4, #4
    b.lo  1b
    // Add c[0..3]
    ldp x4, x5, [sp, #48]
    ldp x6, x7, [sp, #64]
    ldp x8, x9, [x24, #0]
    ldp x10, x11, [x24, #16]
    adds x4, x4, x8
    adcs x5, x5, x9
    adcs x6, x6, x10
    adcs x7, x7, x11
    stp  x4, x5, [sp, #48]
    stp  x6, x7, [sp, #64]
    ldp  x4, x5, [sp, #80]
    ldp  x6, x7, [sp, #96]
    adcs x4, x4, xzr
    adcs x5, x5, xzr
    adcs x6, x6, xzr
    adc  x7, x7, xzr
    stp  x4, x5, [sp, #80]
    stp  x6, x7, [sp, #96]
    mov  x0, x23
    add  x1, sp, #48
    bl   ed_sc_reduce
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ed_decode(x0=out128, x1=in32) -> x0=0 ok, -1 invalid
ed_decode:
    stp x29, x30, [sp, #-368]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    // [sp+48]: y(32), [sp+80]: y2(32), [sp+112]: u(32), [sp+144]: v(32),
    // [sp+176]: x(32), [sp+208]: tmp(32), [sp+240]: one(32), [sp+272]: cand(32), [sp+304]: base(32)
    mov x23, x0
    add x0, sp, #48
    mov x2, #32
    bl pe_memcpy
    ldrb w24, [sp, #79]
    lsr w24, w24, #7            // sign bit
    ldrb w9, [sp, #79]
    and w9, w9, #0x7f
    strb w9, [sp, #79]
    // one = 1
    mov x9, #1
    stp x9, xzr, [sp, #240]
    stp xzr, xzr, [sp, #256]
    // y2 = y^2; u = y2 - 1; v = d*y2 + 1
    add x0, sp, #80
    add x1, sp, #48
    bl fe4_sq
    add x0, sp, #112
    add x1, sp, #80
    add x2, sp, #240
    bl fe4_sub
    add x0, sp, #144
    add x1, sp, #80
    adr x2, .Led_d
    bl fe4_mul
    add x0, sp, #144
    add x1, sp, #144
    add x2, sp, #240
    bl fe4_add
    // x = (u * v^7)^((p-5)/8) * u * v^3
    // Compute z = u * v^7: v3 = v^3 ([sp+208]), v7 = v3^2 * v ([sp+272]), base = u * v7 ([sp+304])
    add x0, sp, #208
    add x1, sp, #144
    bl fe4_sq
    add x0, sp, #208
    add x1, sp, #208
    add x2, sp, #144
    bl fe4_mul  // v3
    add x0, sp, #272
    add x1, sp, #208
    bl fe4_sq
    add x0, sp, #272
    add x1, sp, #272
    add x2, sp, #144
    bl fe4_mul  // v7
    add x0, sp, #304
    add x1, sp, #112
    add x2, sp, #272
    bl fe4_mul  // base = u*v7
    // Raise base to (p-5)/8 = 2^252 - 3 = 0x0fff...fffd (bits 0..251, only bit 1 is 0!)
    mov x9, #1
    stp x9, xzr, [sp, #176]
    stp xzr, xzr, [sp, #192]
    mov x25, #0
1:  cmp x25, #1
    b.eq 2f
    add x0, sp, #176
    add x1, sp, #176
    add x2, sp, #304
    bl fe4_mul
    2:  add x0, sp, #304
    add x1, sp, #304
    bl fe4_sq
    add x25, x25, #1
    cmp x25, #252
    b.lo 1b
    // x = x * u * v3
    add x0, sp, #176
    add x1, sp, #176
    add x2, sp, #112
    bl fe4_mul
    add x0, sp, #176
    add x1, sp, #176
    add x2, sp, #208
    bl fe4_mul
    // Check v*x^2 == u
    add x0, sp, #272
    add x1, sp, #176
    bl fe4_sq
    add x0, sp, #272
    add x1, sp, #272
    add x2, sp, #144
    bl fe4_mul
    add x0, sp, #272
    add x1, sp, #272
    add x2, sp, #112
    bl fe4_sub
    add x0, sp, #272
    add x1, sp, #272
    bl fe4_freeze
    ldp x9, x10, [sp, #272]
    ldp x11, x12, [sp, #288]
    orr x9, x9, x10
    orr x11, x11, x12
    orr x9, x9, x11
    cbz x9, 3f
    // Try x *= sqrt(-1)
    add x0, sp, #176
    add x1, sp, #176
    adr x2, .Led_i
    bl fe4_mul
    add x0, sp, #272
    add x1, sp, #176
    bl fe4_sq
    add x0, sp, #272
    add x1, sp, #272
    add x2, sp, #144
    bl fe4_mul
    add x0, sp, #272
    add x1, sp, #272
    add x2, sp, #112
    bl fe4_sub
    add x0, sp, #272
    add x1, sp, #272
    bl fe4_freeze
    ldp x9, x10, [sp, #272]
    ldp x11, x12, [sp, #288]
    orr x9, x9, x10
    orr x11, x11, x12
    orr x9, x9, x11
    cbnz x9, 8f
    3:  add x0, sp, #176
    add x1, sp, #176
    bl fe4_freeze
    ldrb w9, [sp, #176]
    and w9, w9, #1
    cmp w9, w24
    b.eq 4f
    // Negate x: x = 0 - x
    stp xzr, xzr, [sp, #272]
    stp xzr, xzr, [sp, #288]
    add x0, sp, #176
    add x1, sp, #272
    add x2, sp, #176
    bl fe4_sub
    4:  mov x0, x23
    add x1, sp, #176
    mov x2, #32
    bl pe_memcpy
    add x0, x23, #32
    add x1, sp, #48
    mov x2, #32
    bl pe_memcpy
    add x0, x23, #64
    add x1, sp, #240
    mov x2, #32
    bl pe_memcpy
    add x0, x23, #96
    mov x1, x23
    add x2, x23, #32
    bl fe4_mul
    mov x0, #0
    b 9f
8:  mov x0, #-1
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #368
    ret

// ============================================================================
// 4. P-256 (secp256r1) Field & Point Ops in Pure ARM64 Assembly
// ============================================================================
.p2align 4
.Lp256_p:
    .quad 0xffffffffffffffff, 0x00000000ffffffff, 0x0000000000000000, 0xffffffff00000001
.Lp256_b:
    .quad 0x3bce3c3e27d2604b, 0x651d06b0cc53b0f6, 0xb3ebbd55769886bc, 0x5ac635d8aa3a93e7
.Lp256_gx:
    .quad 0xf4a13945d898c296, 0x77037d812deb33a0, 0xf8bce6e563a440f2, 0x6b17d1f2e12c4247
.Lp256_gy:
    .quad 0xcbb6406837bf51f5, 0x2bce33576b315ece, 0x8ee7eb4a7c0f9e16, 0x4fe342e2fe1a7f9b

// p256_add(x0=out, x1=a, x2=b) mod P256_P
p256_add:
    ldp x3, x4, [x1, #0]
    ldp x5, x6, [x1, #16]
    ldp x7, x8, [x2, #0]
    ldp x9, x10, [x2, #16]
    adds x3, x3, x7
    adcs x4, x4, x8
    adcs x5, x5, x9
    adcs x6, x6, x10
    adc  x11, xzr, xzr
    adr  x12, .Lp256_p
    ldp  x7, x8, [x12, #0]
    ldp  x9, x10, [x12, #16]
    subs x13, x3, x7
    sbcs x14, x4, x8
    sbcs x15, x5, x9
    sbcs x16, x6, x10
    sbcs x17, x11, xzr
    csel x3, x13, x3, hs
    csel x4, x14, x4, hs
    csel x5, x15, x5, hs
    csel x6, x16, x6, hs
    stp  x3, x4, [x0, #0]
    stp  x5, x6, [x0, #16]
    ret

// p256_sub(x0=out, x1=a, x2=b) mod P256_P
p256_sub:
    ldp x3, x4, [x1, #0]
    ldp x5, x6, [x1, #16]
    ldp x7, x8, [x2, #0]
    ldp x9, x10, [x2, #16]
    subs x3, x3, x7
    sbcs x4, x4, x8
    sbcs x5, x5, x9
    sbcs x6, x6, x10
    cset x11, cc                // borrow
    adr  x12, .Lp256_p
    ldp  x7, x8, [x12, #0]
    ldp  x9, x10, [x12, #16]
    adds x13, x3, x7
    adcs x14, x4, x8
    adcs x15, x5, x9
    adc  x16, x6, x10
    cmp  x11, #0
    csel x3, x13, x3, ne
    csel x4, x14, x4, ne
    csel x5, x15, x5, ne
    csel x6, x16, x6, ne
    stp  x3, x4, [x0, #0]
    stp  x5, x6, [x0, #16]
    ret

// p256_mul(x0=out, x1=a, x2=b) — 512-bit product reduced mod P256_P (1 bit per round)
// p256_mul_n(x0=out, x1=a, x2=b) — 512-bit product reduced mod P256_N (ECDSA group order, #89)
p256_mul:
    adr x3, .Lp256_p
    b p256_mul_mod
p256_mul_n:
    adr x3, .Lp256_n
p256_mul_mod:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    mov x23, x0
    mov x24, x3                 // modulus ptr (P256_P or P256_N)
    stp xzr, xzr, [sp, #48]
    stp xzr, xzr, [sp, #64]
    stp xzr, xzr, [sp, #80]
    stp xzr, xzr, [sp, #96]
    // 4x4 product -> [sp+48..111]
    mov x3, #0
1:  ldr x4, [x1, x3, lsl #3]
    mov x5, #0
    mov x6, #0
    add x14, sp, #48
    add x14, x14, x3, lsl #3
2:  ldr x7, [x2, x5, lsl #3]
    mul   x8, x4, x7
    umulh x9, x4, x7
    ldr   x10, [x14, x5, lsl #3]
    adds  x10, x10, x8
    adc   x9, x9, xzr
    adds  x10, x10, x6
    adc   x6, x9, xzr
    str   x10, [x14, x5, lsl #3]
    add   x5, x5, #1
    cmp   x5, #4
    b.lo  2b
    str   x6, [x14, #32]
    add   x3, x3, #1
    cmp   x3, #4
    b.lo  1b

    // Reduce [sp+48..111] mod M (1 bit per round across the lower 256 bits):
    // Start with r = upper 256 bits [sp+80..111], shift in 256 bits from [sp+48..79]
    ldp x10, x11, [x24, #0]
    ldp x12, x13, [x24, #16]
    ldp x3, x4, [sp, #80]
    ldp x5, x6, [sp, #96]
    // Ensure initial r < P
    subs x0, x3, x10
    sbcs x1, x4, x11
    sbcs x2, x5, x12
    sbcs x7, x6, x13
    csel x3, x0, x3, hs
    csel x4, x1, x4, hs
    csel x5, x2, x5, hs
    csel x6, x7, x6, hs

    mov x8, #255
3:  lsr x9, x8, #6
    add x15, sp, #48
    ldr x15, [x15, x9, lsl #3]
    and x9, x8, #63
    lsr x15, x15, x9
    and x15, x15, #1            // next bit
    // r = (r << 1) | bit
    lsr x9, x6, #63             // top carry
    lsl x6, x6, #1
    orr x6, x6, x5, lsr #63
    lsl x5, x5, #1
    orr x5, x5, x4, lsr #63
    lsl x4, x4, #1
    orr x4, x4, x3, lsr #63
    lsl x3, x3, #1
    orr x3, x3, x15
    subs x0, x3, x10
    sbcs x1, x4, x11
    sbcs x2, x5, x12
    sbcs x7, x6, x13
    sbcs x16, x9, xzr
    csel x3, x0, x3, hs
    csel x4, x1, x4, hs
    csel x5, x2, x5, hs
    csel x6, x7, x6, hs
    subs x8, x8, #1
    b.ge 3b

    stp x3, x4, [x23, #0]
    stp x5, x6, [x23, #16]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

p256_sq:
    mov x2, x1
    b p256_mul

// p256_inv(x0=out, x1=a) — a^(P256_P - 2)
p256_inv:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    // [sp+48]: res(32), [sp+80]: base(32), [sp+112]: exp(32)
    mov x23, x0
    add x0, sp, #80
    mov x2, #32
    bl pe_memcpy
    mov x9, #1
    stp x9, xzr, [sp, #48]
    stp xzr, xzr, [sp, #64]
    adr x9, .Lp256_p
    ldp x10, x11, [x9, #0]
    ldp x12, x13, [x9, #16]
    sub x10, x10, #2
    stp x10, x11, [sp, #112]
    stp x12, x13, [sp, #128]
    mov x24, #0
1:  lsr x9, x24, #6
    add x10, sp, #112
    ldr x10, [x10, x9, lsl #3]
    and x9, x24, #63
    lsr x10, x10, x9
    tbz x10, #0, 2f
    add x0, sp, #48
    add x1, sp, #48
    add x2, sp, #80
    bl p256_mul
    2:  add x0, sp, #80
    add x1, sp, #80
    bl p256_sq
    add x24, x24, #1
    cmp x24, #256
    b.lo 1b
    mov x0, x23
    add x1, sp, #48
    mov x2, #32
    bl pe_memcpy
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// Constant-time select helpers (dst = cond != 0 ? a : b)
// p256_ct_sel32(x0=dst, x1=a, x2=b, x3=cond)
p256_ct_sel32:
    cmp x3, #0
    .irp off, 0, 8, 16, 24
    ldr x4, [x1, #\off]
    ldr x5, [x2, #\off]
    csel x4, x4, x5, ne
    str x4, [x0, #\off]
    .endr
    ret

// p256_ct_sel72(x0=dst, x1=a, x2=b, x3=cond)
p256_ct_sel72:
    cmp x3, #0
    .irp off, 0, 8, 16, 24, 32, 40, 48, 56, 64
    ldr x4, [x1, #\off]
    ldr x5, [x2, #\off]
    csel x4, x4, x5, ne
    str x4, [x0, #\off]
    .endr
    ret

// p256_point_valid(x0=pt72) -> x0=1 if valid point on P-256 curve, 0 otherwise (H8)
// Checks: pt.inf == 0, 0 <= x < p, 0 <= y < p, y^2 == x^3 - 3x + b (mod p).
p256_point_valid:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    // [sp+32..63]: lhs (y^2), [sp+64..95]: rhs, [sp+96..127]: t (x^2)
    mov x23, x0
    ldr x9, [x23, #64]
    cbnz x9, .Lpv_bad
    adr x10, .Lp256_p
    ldp x4, x5, [x10, #0]
    ldp x6, x7, [x10, #16]
    // Check x < p
    ldp x0, x1, [x23, #0]
    ldp x2, x3, [x23, #16]
    subs xzr, x0, x4
    sbcs xzr, x1, x5
    sbcs xzr, x2, x6
    sbcs xzr, x3, x7
    b.hs .Lpv_bad
    // Check y < p
    ldp x0, x1, [x23, #32]
    ldp x2, x3, [x23, #48]
    subs xzr, x0, x4
    sbcs xzr, x1, x5
    sbcs xzr, x2, x6
    sbcs xzr, x3, x7
    b.hs .Lpv_bad
    // lhs = y^2 mod p
    add x0, sp, #32
    add x1, x23, #32
    bl p256_sq
    // t = x^2 mod p; rhs = t * x mod p = x^3
    add x0, sp, #96
    mov x1, x23
    bl p256_sq
    add x0, sp, #64
    add x1, sp, #96
    mov x2, x23
    bl p256_mul
    // rhs = x^3 - 3x
    add x0, sp, #64
    add x1, sp, #64
    mov x2, x23
    bl p256_sub
    add x0, sp, #64
    add x1, sp, #64
    mov x2, x23
    bl p256_sub
    add x0, sp, #64
    add x1, sp, #64
    mov x2, x23
    bl p256_sub
    // rhs = x^3 - 3x + b
    add x0, sp, #64
    add x1, sp, #64
    adr x2, .Lp256_b
    bl p256_add
    // Check lhs == rhs
    add x0, sp, #32
    add x1, sp, #64
    mov x2, #32
    bl pe_ct_memcmp
    cmp x0, #0
    cset x0, eq
    b .Lpv_ret
.Lpv_bad:
    mov x0, #0
.Lpv_ret:
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// P256 affine point (64B + 8B inf flag = 72B): X(+0), Y(+32), inf(+64)
// p256_pt_add(x0=out72, x1=p72, x2=q72) — Constant-time (zero secret-dependent branches, H8!)
p256_pt_add:
    stp x29, x30, [sp, #-400]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64]:  lam(32), [sp+96]:  num_dbl(32), [sp+128]: den_dbl(32)
    // [sp+160]: num_add(32), [sp+192]: den_add(32), [sp+224]: num(32), [sp+256]: den(32)
    // [sp+288]: res(72B: rx+0, ry+32, inf+64), [sp+368]: t(32)
    mov x23, x0
    mov x24, x1
    mov x25, x2
    // x_eq = (p.X == q.X), y_eq = (p.Y == q.Y)
    mov x0, x24
    mov x1, x25
    mov x2, #32
    bl pe_ct_memcmp
    eor x26, x0, #1             // x_eq (1 if equal)
    add x0, x24, #32
    add x1, x25, #32
    mov x2, #32
    bl pe_ct_memcmp
    eor x27, x0, #1             // y_eq (1 if equal)
    and x28, x26, x27           // is_dbl = x_eq & y_eq
    bic x26, x26, x27           // is_neg = x_eq & !y_eq

    // Doubling slope: num_dbl = 3*px^2 - 3, den_dbl = 2*py
    add x0, sp, #96
    mov x1, x24
    bl p256_sq
    add x0, sp, #368
    add x1, sp, #96
    add x2, sp, #96
    bl p256_add
    add x0, sp, #96
    add x1, sp, #96
    add x2, sp, #368
    bl p256_add
    mov x9, #3
    stp x9, xzr, [sp, #368]
    stp xzr, xzr, [sp, #384]
    add x0, sp, #96
    add x1, sp, #96
    add x2, sp, #368
    bl p256_sub
    add x0, sp, #128
    add x1, x24, #32
    add x2, x24, #32
    bl p256_add

    // Addition slope: num_add = qy - py, den_add = qx - px
    add x0, sp, #160
    add x1, x25, #32
    add x2, x24, #32
    bl p256_sub
    add x0, sp, #192
    mov x1, x25
    mov x2, x24
    bl p256_sub

    // Constant-time select (num, den) based on is_dbl (x28)
    add x0, sp, #224
    add x1, sp, #96
    add x2, sp, #160
    mov x3, x28
    bl p256_ct_sel32
    add x0, sp, #256
    add x1, sp, #128
    add x2, sp, #192
    mov x3, x28
    bl p256_ct_sel32

    // lam = num * den^-1
    add x0, sp, #368
    add x1, sp, #256
    bl p256_inv
    add x0, sp, #64
    add x1, sp, #224
    add x2, sp, #368
    bl p256_mul

    // rx = lam^2 - px - qx -> [sp+288]
    add x0, sp, #288
    add x1, sp, #64
    bl p256_sq
    add x0, sp, #288
    add x1, sp, #288
    mov x2, x24
    bl p256_sub
    add x0, sp, #288
    add x1, sp, #288
    mov x2, x25
    bl p256_sub

    // ry = lam*(px - rx) - py -> [sp+320]
    add x0, sp, #368
    mov x1, x24
    add x2, sp, #288
    bl p256_sub
    add x0, sp, #320
    add x1, sp, #64
    add x2, sp, #368
    bl p256_mul
    add x0, sp, #320
    add x1, sp, #320
    add x2, x24, #32
    bl p256_sub

    // res.inf = is_neg (x26)
    str x26, [sp, #352]
    // If q.inf != 0 -> res = p
    add x0, sp, #288
    mov x1, x24
    add x2, sp, #288
    ldr x3, [x25, #64]
    bl p256_ct_sel72
    // If p.inf != 0 -> out = q else res
    mov x0, x23
    mov x1, x25
    add x2, sp, #288
    ldr x3, [x24, #64]
    bl p256_ct_sel72

    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #400
    ret

// p256_scalarmult(x0=out72, x1=base72, x2=scalar_be32) — Constant-time (H8!)
p256_scalarmult:
    stp x29, x30, [sp, #-304]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    // [sp+48..119]: acc(72), [sp+128..199]: cur(72), [sp+208..279]: tmp(72)
    mov x23, x0
    mov x24, x2
    add x0, sp, #128
    mov x2, #72
    bl pe_memcpy
    add x0, sp, #48
    mov w1, #0
    mov x2, #64
    bl pe_memset
    mov x9, #1
    str x9, [sp, #48 + 64]      // acc.inf = 1
    // Scalar is big-endian 32 bytes: bit 0 is LSB of byte 31!
    mov x25, #0
1:  mov x9, #31
    sub x9, x9, x25, lsr #3
    ldrb w10, [x24, x9]
    and x11, x25, #7
    lsr w10, w10, w11
    and x26, x10, #1            // secret bit (0 or 1)
    // Always add: tmp = acc + cur; acc = ct_sel72(bit, tmp, acc)
    add x0, sp, #208
    add x1, sp, #48
    add x2, sp, #128
    bl p256_pt_add
    add x0, sp, #48
    add x1, sp, #208
    add x2, sp, #48
    mov x3, x26
    bl p256_ct_sel72
    // Always double: cur = cur + cur
    add x0, sp, #128
    add x1, sp, #128
    add x2, sp, #128
    bl p256_pt_add
    add x25, x25, #1
    cmp x25, #256
    b.lo 1b
    mov x0, x23
    add x1, sp, #48
    mov x2, #72
    bl pe_memcpy
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #304
    ret

// p256_be_to_le4(x0=dst_le32, x1=src_be32) & vice versa
p256_swap32:
    ldr x2, [x1, #0]
    ldr x3, [x1, #8]
    ldr x4, [x1, #16]
    ldr x5, [x1, #24]
    rev x2, x2
    rev x3, x3
    rev x4, x4
    rev x5, x5
    stp x5, x4, [x0, #0]
    stp x3, x2, [x0, #16]
    ret

// ============================================================================
// Dispatch Handlers for Ops 13..19 (X25519, Ed25519, P-256)
// ============================================================================
// Op 13: crypto.x25519Public(priv: u8[], outPub: u8[]) -> 32
.Lpe_op_x25519_pub:
    ldr x9, [x19, #8]
    cmp x9, #32
    b.lo .Lpe_ret_neg1
    ldr x9, [x19, #24]
    cmp x9, #32
    b.lo .Lpe_ret_neg1
    ldr x0, [x19, #16]          // outPub
    ldr x1, [x19, #0]           // priv
    bl pe_x25519_public
    b .Lpe_ret

// Op 14: crypto.x25519Shared(priv: u8[], peerPub: u8[], outShared: u8[]) -> 32 or -1
.Lpe_op_x25519_shared:
    ldr x9, [x19, #8]
    cmp x9, #32
    b.lo .Lpe_ret_neg1
    ldr x9, [x19, #24]
    cmp x9, #32
    b.lo .Lpe_ret_neg1
    ldr x9, [x19, #40]
    cmp x9, #32
    b.lo .Lpe_ret_neg1
    ldr x0, [x19, #32]
    ldr x1, [x19, #0]
    ldr x2, [x19, #16]
    bl pe_x25519_raw
    b .Lpe_ret

// Op 15: crypto.ed25519Public(seed: u8[], outPub: u8[]) -> 32 (#806: calls pe_ed25519_pub_raw)
.Lpe_op_ed25519_pub:
    ldr x9, [x19, #8]
    cmp x9, #32
    b.lo .Lpe_ret_neg1
    ldr x9, [x19, #24]
    cmp x9, #32
    b.lo .Lpe_ret_neg1
    ldr x0, [x19, #0]
    ldr x1, [x19, #16]
    bl pe_ed25519_pub_raw
    mov x0, #32
    b .Lpe_ret

// Op 16: crypto.ed25519Sign(seed: u8[], msg: u8[], outSig: u8[]) -> 64 (#806: calls pe_ed25519_sign_raw)
.Lpe_op_ed25519_sign:
    ldr x9, [x19, #8]
    cmp x9, #32
    b.lo .Lpe_ret_neg1
    ldr x9, [x19, #40]
    cmp x9, #64
    b.lo .Lpe_ret_neg1
    ldr x0, [x19, #0]
    ldr x1, [x19, #16]
    ldr x2, [x19, #24]
    ldr x3, [x19, #32]
    bl pe_ed25519_sign_raw
    mov x0, #64
    b .Lpe_ret

// ============================================================================
// 5. ECDSA P-256 (secp256r1) SHA-256 Signing (#89)
//    pe_ecdsa_p256_sign_der(x0=priv_be32, x1=msg, x2=mlen, x3=der_out) -> x0=der_len
// ============================================================================
.p2align 4
.Lp256_n:
    .quad 0xf3b9cac2fc632551, 0xbce6faada7179e84, 0xffffffffffffffff, 0xffffffff00000000
.Lp256_n_m2:
    .quad 0xf3b9cac2fc63254f, 0xbce6faada7179e84, 0xffffffffffffffff, 0xffffffff00000000
.Lp256_base_g:
    .quad 0xf4a13945d898c296, 0x77037d812deb33a0, 0xf8bce6e563a440f2, 0x6b17d1f2e12c4247
    .quad 0xcbb6406837bf51f5, 0x2bce33576b315ece, 0x8ee7eb4a7c0f9e16, 0x4fe342e2fe1a7f9b
.p2align 2

// p256_add_n(x0=out, x1=a, x2=b) — (a + b) mod P256_N
p256_add_n:
    ldp x3, x4, [x1, #0]
    ldp x5, x6, [x1, #16]
    ldp x7, x8, [x2, #0]
    ldp x9, x10, [x2, #16]
    adds x3, x3, x7
    adcs x4, x4, x8
    adcs x5, x5, x9
    adcs x6, x6, x10
    adc  x11, xzr, xzr
    adr x14, .Lp256_n
    ldp x7, x8, [x14, #0]
    ldp x9, x10, [x14, #16]
    subs x12, x3, x7
    sbcs x13, x4, x8
    sbcs x14, x5, x9
    sbcs x15, x6, x10
    sbcs x16, x11, xzr
    csel x3, x12, x3, hs
    csel x4, x13, x4, hs
    csel x5, x14, x5, hs
    csel x6, x15, x6, hs
    stp x3, x4, [x0, #0]
    stp x5, x6, [x0, #16]
    ret

// p256_inv_n(x0=out, x1=a) — a^(P256_N - 2) mod P256_N
p256_inv_n:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    // [sp+48]: res(32), [sp+80]: base(32)
    mov x23, x0
    add x0, sp, #80
    mov x2, #32
    bl pe_memcpy
    mov x9, #1
    stp x9, xzr, [sp, #48]
    stp xzr, xzr, [sp, #64]
    mov x24, #0
1:  adr x9, .Lp256_n_m2
    lsr x10, x24, #6
    ldr x11, [x9, x10, lsl #3]
    and x10, x24, #63
    lsr x11, x11, x10
    tbz x11, #0, 2f
    add x0, sp, #48
    add x1, sp, #48
    add x2, sp, #80
    bl p256_mul_n
2:  add x0, sp, #80
    add x1, sp, #80
    add x2, sp, #80
    bl p256_mul_n
    add x24, x24, #1
    cmp x24, #256
    b.lo 1b
    mov x0, x23
    add x1, sp, #48
    mov x2, #32
    bl pe_memcpy
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// pe_ecdsa_p256_sign_der(x0=priv_be32, x1=msg, x2=mlen, x3=der_out) -> x0=der_len
pe_ecdsa_p256_sign_der:
    sub sp, sp, #512
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    // [sp+48..79]:   z_le (32B)
    // [sp+80..111]:  d_le (32B)
    // [sp+112..143]: k_be (32B)
    // [sp+144..175]: k_le (32B)
    // [sp+176..207]: r_le (32B)
    // [sp+208..239]: s_le (32B)
    // [sp+240..271]: tmp32 (32B)
    // [sp+272..343]: G (72B)
    // [sp+352..423]: R (72B)
    // [sp+432..463]: r_be (32B)
    // [sp+464..495]: s_be (32B)
    mov x23, x0                 // priv_be32
    mov x24, x3                 // der_out
    // z_be = SHA256(msg, mlen) -> [sp+240], then swap to z_le at [sp+48]
    mov x0, x1
    mov x1, x2
    add x2, sp, #240
    bl pe_sha256_raw
    add x0, sp, #48
    add x1, sp, #240
    bl p256_swap32
    // Reduce z_le mod n if >= n
    add x0, sp, #48
    add x1, sp, #48
    add x2, sp, #240
    stp xzr, xzr, [sp, #240]
    stp xzr, xzr, [sp, #256]
    bl p256_add_n
    // d_le = swap32(priv_be32)
    add x0, sp, #80
    mov x1, x23
    bl p256_swap32
    // Prepare G at [sp+272..343]
    add x0, sp, #272
    adr x1, .Lp256_base_g
    mov x2, #64
    bl pe_memcpy
    str xzr, [sp, #336]
    mov x25, #64                // max rejection-sampling attempts (C8)

.Lecdsa_retry:
    // Unbiased rejection sampling in [1, n-1] (C8: no bit masking/forcing, verify CSPRNG!)
    cbz x25, .Lecdsa_fail
    sub x25, x25, #1
    add x0, sp, #112
    mov x1, #32
    bl pe_getrandom
    cbnz x0, .Lecdsa_fail
    add x0, sp, #144
    add x1, sp, #112
    bl p256_swap32              // k_le at [sp+144..175]
    ldp x9, x10, [sp, #144]
    ldp x11, x12, [sp, #160]
    orr x0, x9, x10
    orr x1, x11, x12
    orr x0, x0, x1
    cbz x0, .Lecdsa_retry       // reject k == 0
    adr x13, .Lp256_n
    ldp x4, x5, [x13, #0]
    ldp x6, x7, [x13, #16]
    subs xzr, x9, x4
    sbcs xzr, x10, x5
    sbcs xzr, x11, x6
    sbcs xzr, x12, x7
    b.hs .Lecdsa_retry          // reject k >= n
    // R = k * G
    add x0, sp, #352
    add x1, sp, #272
    add x2, sp, #112
    bl p256_scalarmult
    ldr x9, [sp, #416]          // R.inf
    cbnz x9, .Lecdsa_retry
    // r_le = R.x mod n
    add x0, sp, #176
    add x1, sp, #352
    add x2, sp, #240            // zero32
    bl p256_add_n
    ldp x9, x10, [sp, #176]
    ldp x11, x12, [sp, #192]
    orr x9, x9, x10
    orr x11, x11, x12
    orr x9, x9, x11
    cbz x9, .Lecdsa_retry
    // k_inv = k_le^-1 mod n -> [sp+208]
    add x0, sp, #208
    add x1, sp, #144
    bl p256_inv_n
    // tmp32 = r * d mod n
    add x0, sp, #240
    add x1, sp, #176
    add x2, sp, #80
    bl p256_mul_n
    // tmp32 = (z + r*d) mod n
    add x0, sp, #240
    add x1, sp, #48
    add x2, sp, #240
    bl p256_add_n
    // s_le = k_inv * (z + r*d) mod n -> [sp+208]
    add x0, sp, #208
    add x1, sp, #208
    add x2, sp, #240
    bl p256_mul_n
    ldp x9, x10, [sp, #208]
    ldp x11, x12, [sp, #224]
    orr x9, x9, x10
    orr x11, x11, x12
    orr x9, x9, x11
    cbz x9, .Lecdsa_retry
    // Convert r_le, s_le to big-endian r_be[432], s_be[464]
    add x0, sp, #432
    add x1, sp, #176
    bl p256_swap32
    add x0, sp, #464
    add x1, sp, #208
    bl p256_swap32
    // DER encode: 30 <seq_len> 02 <rlen> <r> 02 <slen> <s>
    mov x25, #2                 // pos inside der_out (leave room for 30, seq_len)
    add x26, sp, #432           // encode r_be then s_be
    mov x14, #0                 // 0=r, 1=s
.Lecdsa_der_int:
    mov x9, #0
1:  cmp x9, #31
    b.hs 2f
    ldrb w10, [x26, x9]
    cbnz w10, 2f
    add x9, x9, #1
    b 1b
2:  mov x11, #32
    sub x11, x11, x9            // raw len
    ldrb w10, [x26, x9]
    tst w10, #0x80
    cset x12, ne                // pad0 = (msb >= 0x80) ? 1 : 0
    mov w13, #0x02
    strb w13, [x24, x25]
    add x25, x25, #1
    add x13, x11, x12
    strb w13, [x24, x25]
    add x25, x25, #1
    cbz x12, 3f
    strb wzr, [x24, x25]
    add x25, x25, #1
3:  add x0, x24, x25
    add x1, x26, x9
    mov x2, x11
    stp x11, x14, [sp, #-16]!
    bl pe_memcpy
    ldp x11, x14, [sp], #16
    add x25, x25, x11
    cbnz x14, .Lecdsa_der_done
    mov x14, #1
    add x26, sp, #464
    b .Lecdsa_der_int
.Lecdsa_der_done:
    mov w9, #0x30
    strb w9, [x24, #0]
    sub x10, x25, #2
    strb w10, [x24, #1]
    mov x0, x25                 // total DER length (68..72)
    b .Lecdsa_exit
.Lecdsa_fail:
    mov x0, #-1
.Lecdsa_exit:
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #512
    ret

// pe_ecdsa_p256_verify_der(x0=pub65, x1=msg, x2=mlen, x3=der, x4=dlen) -> x0=1 ok, 0 fail (C7)
pe_ecdsa_p256_verify_der:
    sub sp, sp, #672
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..95]:   z_le,  [sp+96..127]:  r_le,  [sp+128..159]: s_le
    // [sp+160..191]: w_le,  [sp+192..223]: u1_le, [sp+224..255]: u2_le
    // [sp+256..287]: u1_be, [sp+288..319]: u2_be, [sp+320..351]: tmp32/zero32
    // [sp+352..423]: Q(72), [sp+432..503]: P1(72), [sp+512..583]: P2(72), [sp+592..663]: G(72)
    mov x23, x0                 // pub65
    mov x24, x1                 // msg
    mov x25, x2                 // mlen
    mov x26, x3                 // der
    mov x27, x4                 // dlen

    // 1. Validate uncompressed P-256 public key Q on curve
    ldrb w9, [x23, #0]
    cmp w9, #4
    b.ne .Lev_fail
    add x0, sp, #352
    add x1, x23, #1
    bl p256_swap32
    add x0, sp, #384
    add x1, x23, #33
    bl p256_swap32
    str xzr, [sp, #416]
    add x0, sp, #352
    bl p256_point_valid
    cbz x0, .Lev_fail

    // 2. Strictly parse DER SEQUENCE { INTEGER r, INTEGER s }
    cmp x27, #8
    b.lo .Lev_fail
    ldrb w9, [x26, #0]
    cmp w9, #0x30
    b.ne .Lev_fail
    ldrb w9, [x26, #1]
    add x9, x9, #2
    cmp x9, x27
    b.ne .Lev_fail
    mov x28, #2                 // pos
    // Parse r -> [sp+96] then s -> [sp+128]
    mov x14, #0                 // 0=r, 1=s
.Lev_int_lp:
    add x9, x28, #2
    cmp x9, x27
    b.hi .Lev_fail
    ldrb w9, [x26, x28]
    cmp w9, #0x02
    b.ne .Lev_fail
    add x28, x28, #1
    ldrb w10, [x26, x28]        // ilen
    add x28, x28, #1
    cbz w10, .Lev_fail
    add x9, x28, x10
    cmp x9, x27
    b.hi .Lev_fail
    ldrb w11, [x26, x28]
    tbnz w11, #7, .Lev_fail     // reject negative ASN.1 integer
    cbnz w11, 1f
    cmp w10, #1
    b.ls 1f
    add x28, x28, #1
    sub w10, w10, #1
1:  cmp w10, #32
    b.hi .Lev_fail
    stp x10, x14, [sp, #-16]!
    add x0, sp, #(320 + 16)
    mov w1, #0
    mov x2, #32
    bl pe_memset
    ldp x10, x14, [sp]
    mov x9, #32
    sub x9, x9, x10
    add x0, sp, #(320 + 16)
    add x0, x0, x9
    add x1, x26, x28
    mov x2, x10
    bl pe_memcpy
    ldp x10, x14, [sp], #16
    add x28, x28, x10
    add x0, sp, #96
    add x1, sp, #128
    cmp x14, #0
    csel x0, x0, x1, eq
    add x1, sp, #320
    str x14, [sp, #-16]!
    bl p256_swap32
    ldr x14, [sp], #16
    cbnz x14, 2f
    mov x14, #1
    b .Lev_int_lp
2:  cmp x28, x27
    b.ne .Lev_fail

    // 3. Validate 1 <= r_le < n and 1 <= s_le < n
    adr x13, .Lp256_n
    ldp x4, x5, [x13, #0]
    ldp x6, x7, [x13, #16]
    ldp x9, x10, [sp, #96]
    ldp x11, x12, [sp, #112]
    orr x0, x9, x10
    orr x1, x11, x12
    orr x0, x0, x1
    cbz x0, .Lev_fail
    subs xzr, x9, x4
    sbcs xzr, x10, x5
    sbcs xzr, x11, x6
    sbcs xzr, x12, x7
    b.hs .Lev_fail
    ldp x9, x10, [sp, #128]
    ldp x11, x12, [sp, #144]
    orr x0, x9, x10
    orr x1, x11, x12
    orr x0, x0, x1
    cbz x0, .Lev_fail
    subs xzr, x9, x4
    sbcs xzr, x10, x5
    sbcs xzr, x11, x6
    sbcs xzr, x12, x7
    b.hs .Lev_fail

    // 4. z_le = swap32(SHA256(msg, mlen)) mod n
    mov x0, x24
    mov x1, x25
    add x2, sp, #320
    bl pe_sha256_raw
    add x0, sp, #64
    add x1, sp, #320
    bl p256_swap32
    stp xzr, xzr, [sp, #320]
    stp xzr, xzr, [sp, #336]
    add x0, sp, #64
    add x1, sp, #64
    add x2, sp, #320
    bl p256_add_n

    // 5. w = s^-1 mod n, u1 = z*w mod n, u2 = r*w mod n
    add x0, sp, #160
    add x1, sp, #128
    bl p256_inv_n
    add x0, sp, #192
    add x1, sp, #64
    add x2, sp, #160
    bl p256_mul_n
    add x0, sp, #224
    add x1, sp, #96
    add x2, sp, #160
    bl p256_mul_n
    add x0, sp, #256
    add x1, sp, #192
    bl p256_swap32
    add x0, sp, #288
    add x1, sp, #224
    bl p256_swap32

    // 6. R = u1*G + u2*Q
    add x0, sp, #592
    adr x1, .Lp256_base_g
    mov x2, #64
    bl pe_memcpy
    str xzr, [sp, #656]
    add x0, sp, #432
    add x1, sp, #592
    add x2, sp, #256
    bl p256_scalarmult
    add x0, sp, #512
    add x1, sp, #352
    add x2, sp, #288
    bl p256_scalarmult
    add x0, sp, #432
    add x1, sp, #432
    add x2, sp, #512
    bl p256_pt_add
    ldr x9, [sp, #432 + 64]
    cbnz x9, .Lev_fail

    // 7. v = R.x mod n; valid iff v == r_le
    stp xzr, xzr, [sp, #320]
    stp xzr, xzr, [sp, #336]
    add x0, sp, #320
    add x1, sp, #432
    add x2, sp, #320
    bl p256_add_n
    add x0, sp, #320
    add x1, sp, #96
    mov x2, #32
    bl pe_ct_memcmp
    cmp x0, #0
    cset x0, eq
    b .Lev_ret
.Lev_fail:
    mov x0, #0
.Lev_ret:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #672
    ret

// pe_ed25519_verify_raw(x0=pub32, x1=msg, x2=mlen, x3=sig64) -> x0=1 ok, 0 fail (C7)
pe_ed25519_verify_raw:
    sub sp, sp, #752
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    str x27, [sp, #48]
    // [sp+64..191]: A, [sp+192..319]: R, [sp+320..447]: B/sB, [sp+448..575]: kA/rhs,
    // [sp+576..639]: khash, [sp+640..671]: ksc, [sp+672..703]: enc1, [sp+704..735]: enc2
    mov x23, x0                 // pub
    mov x24, x1                 // msg
    mov x25, x2                 // mlen
    mov x26, x3                 // sig
    // Check S < L
    add x9, x26, #32
    ldp x0, x1, [x9, #0]
    ldp x2, x3, [x9, #16]
    adr x10, .Led_L
    ldp x4, x5, [x10, #0]
    ldp x6, x7, [x10, #16]
    subs x0, x0, x4
    sbcs x1, x1, x5
    sbcs x2, x2, x6
    sbcs x3, x3, x7
    b.hs .Ledv_fail
    add x0, sp, #64
    mov x1, x23
    bl ed_decode
    cbnz x0, .Ledv_fail
    add x0, sp, #192
    mov x1, x26
    bl ed_decode
    cbnz x0, .Ledv_fail
    // k = SHA512(R || pub || msg) mod L
    add x0, x25, #64
    blr x20
    cbz x0, .Ledv_fail
    mov x27, x0
    mov x0, x27
    mov x1, x26
    mov x2, #32
    bl pe_memcpy
    add x0, x27, #32
    mov x1, x23
    mov x2, #32
    bl pe_memcpy
    add x0, x27, #64
    mov x1, x24
    mov x2, x25
    bl pe_memcpy
    mov x0, x27
    add x1, x25, #64
    add x2, sp, #576
    mov x3, #0
    bl pe_sha512_raw
    add x0, sp, #640
    add x1, sp, #576
    bl ed_sc_reduce
    // sB = S*B
    add x0, sp, #320
    bl ed_base_pt
    add x0, sp, #320
    add x1, sp, #320
    add x2, x26, #32
    bl ed_scalarmult
    // rhs = R + k*A
    add x0, sp, #448
    add x1, sp, #64
    add x2, sp, #640
    bl ed_scalarmult
    add x0, sp, #448
    add x1, sp, #192
    add x2, sp, #448
    bl ed_add
    add x0, sp, #672
    add x1, sp, #320
    bl ed_encode
    add x0, sp, #704
    add x1, sp, #448
    bl ed_encode
    add x0, sp, #672
    add x1, sp, #704
    mov x2, #32
    bl pe_ct_memcmp
    cmp x0, #0
    cset x0, eq
    b .Ledv_ret
.Ledv_fail:
    mov x0, #0
.Ledv_ret:
    ldr x27, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #752
    ret

// Op 17: crypto.ed25519Verify(pub: u8[], msg: u8[], sig: u8[]) -> bool (1 or 0)
.Lpe_op_ed25519_verify:
    ldr x9, [x19, #8]
    cmp x9, #32
    b.lo .Lpe_v_false
    ldr x9, [x19, #40]
    cmp x9, #64
    b.lo .Lpe_v_false
    ldr x0, [x19, #0]
    ldr x1, [x19, #16]
    ldr x2, [x19, #24]
    ldr x3, [x19, #32]
    bl pe_ed25519_verify_raw
    b .Lpe_ret
.Lpe_v_false:
    mov x0, #0
    b .Lpe_ret

// Op 18: crypto.p256Public(priv: u8[], outPub65: u8[]) -> 65
.Lpe_op_p256_pub:
    ldr x9, [x19, #8]
    cmp x9, #32
    b.lo .Lpe_ret_neg1
    ldr x9, [x19, #24]
    cmp x9, #65
    b.lo .Lpe_ret_neg1
    sub sp, sp, #160
    // [sp+0..71]: G, [sp+80..151]: R
    mov x0, sp
    adr x1, .Lp256_gx
    mov x2, #32
    bl pe_memcpy
    add x0, sp, #32
    adr x1, .Lp256_gy
    mov x2, #32
    bl pe_memcpy
    str xzr, [sp, #64]
    add x0, sp, #80
    mov x1, sp
    ldr x2, [x19, #0]
    bl p256_scalarmult
    ldr x9, [sp, #80 + 64]
    cbnz x9, 1f
    ldr x23, [x19, #16]
    mov w9, #4
    strb w9, [x23, #0]
    add x0, x23, #1
    add x1, sp, #80
    bl p256_swap32
    add x0, x23, #33
    add x1, sp, #112
    bl p256_swap32
    add sp, sp, #160
    mov x0, #65
    b .Lpe_ret
1:  add sp, sp, #160
    b .Lpe_ret_neg1

// Op 19: crypto.p256Shared(priv: u8[], peerPub65: u8[], outShared32: u8[]) -> 32
.Lpe_op_p256_shared:
    ldr x9, [x19, #8]
    cmp x9, #32
    b.lo .Lpe_ret_neg1
    ldr x9, [x19, #24]
    cmp x9, #65
    b.lo .Lpe_ret_neg1
    ldr x9, [x19, #40]
    cmp x9, #32
    b.lo .Lpe_ret_neg1
    ldr x23, [x19, #16]
    ldrb w9, [x23, #0]
    cmp w9, #4
    b.ne .Lpe_ret_neg1
    sub sp, sp, #160
    mov x0, sp
    add x1, x23, #1
    bl p256_swap32
    add x0, sp, #32
    add x1, x23, #33
    bl p256_swap32
    str xzr, [sp, #64]
    mov x0, sp
    bl p256_point_valid
    cbz x0, 1f
    add x0, sp, #80
    mov x1, sp
    ldr x2, [x19, #0]
    bl p256_scalarmult
    ldr x9, [sp, #80 + 64]
    cbnz x9, 1f
    ldr x0, [x19, #32]
    add x1, sp, #80
    bl p256_swap32
    add sp, sp, #160
    mov x0, #32
    b .Lpe_ret
1:  add sp, sp, #160
    b .Lpe_ret_neg1
