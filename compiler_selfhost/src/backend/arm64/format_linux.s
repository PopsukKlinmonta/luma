// SPDX-License-Identifier: MIT
// Dragon4 shortest round-trip IEEE-754 f64 formatter matching
// compiler/backend/arm64/modules/rt_core_uefi.inc (a64_emit_f64_fmt_dragon4).
// x0 = f64 bits. x1 = allocator for toString or null for print.
.text
.p2align 2
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    str x1, [sp, #16]
    add x1, sp, #32
    bl .Ld4_fmt
    add x1, sp, #32
    sub x2, x0, x1
    ldr x3, [sp, #16]
    cbnz x3, .Lstring
    mov x0, #1
    mov x8, #64
    svc #0
    b .Lreturn
.Lstring:
    strb wzr, [x0]
    add x0, x2, #1
    blr x3
    add x1, sp, #32
    mov x2, x0
1:  ldrb w3, [x1], #1
    strb w3, [x2], #1
    cbnz w3, 1b
.Lreturn:
    ldp x29, x30, [sp], #112
    ret

// Self-contained ARM64 Dragon4 shortest round-trip IEEE-754 f64 formatter.
// ABI: x0 = f64_bits, x1 = dst_buf -> x0 = end_ptr (preserves x19..x30, sp, d0..d31).
.Ld4_fmt:
    lsr x2, x0, #52
    and x2, x2, #0x7ff
    cmp x2, #0x7ff
    b.ne .Ld4_08c
    lsl x3, x0, #12
    cbz x3, .Ld4_038
    mov w4, #0x4e
    strb w4, [x1], #0x1
    mov w4, #0x61
    strb w4, [x1], #0x1
    mov w4, #0x4e
    strb w4, [x1], #0x1
    mov x0, x1
    ret
.Ld4_038:
    tbz x0, #0x3f, .Ld4_044
    mov w4, #0x2d
    strb w4, [x1], #0x1
.Ld4_044:
    mov w4, #0x49
    strb w4, [x1], #0x1
    mov w4, #0x6e
    strb w4, [x1], #0x1
    mov w4, #0x66
    strb w4, [x1], #0x1
    mov w4, #0x69
    strb w4, [x1], #0x1
    mov w4, #0x6e
    strb w4, [x1], #0x1
    mov w4, #0x69
    strb w4, [x1], #0x1
    mov w4, #0x74
    strb w4, [x1], #0x1
    mov w4, #0x79
    strb w4, [x1], #0x1
    mov x0, x1
    ret
.Ld4_08c:
    lsl x3, x0, #1
    cbnz x3, .Ld4_0a4
    mov w4, #0x30
    strb w4, [x1], #0x1
    mov x0, x1
    ret
.Ld4_0a4:
    stp x29, x30, [sp, #-0x60]!
    stp x19, x20, [sp, #0x10]
    stp x21, x22, [sp, #0x20]
    stp x23, x24, [sp, #0x30]
    stp x25, x26, [sp, #0x40]
    stp x27, x28, [sp, #0x50]
    sub sp, sp, #0x2a0
    mov x19, x1
    tbz x0, #0x3f, .Ld4_0d0
    mov w4, #0x2d
    strb w4, [x19], #0x1
.Ld4_0d0:
    and x4, x0, #0xfffffffffffff
    cbz x2, .Ld4_0f4
    orr x28, x4, #0x10000000000000
    sub x27, x2, #0x433
    mov x3, #0x0
    cbnz x4, .Ld4_100
    cmp x2, #0x1
    cset x3, hi
    b .Ld4_100
.Ld4_0f4:
    mov x28, x4
    mov x27, #-0x432
    mov x3, #0x0
.Ld4_100:
    tst x28, #0x1
    cset x25, eq
    clz x5, x28
    mov x6, #0x3f
    sub x5, x6, x5
    add x5, x27, x5
    mov x6, #0x3441
    movk x6, #0x1, lsl #16
    mul x5, x5, x6
    asr x20, x5, #18
    cbz x3, .Ld4_13c
    lsl x5, x28, #2
    mov x6, #0x4
    mov x7, #0x2
    b .Ld4_148
.Ld4_13c:
    lsl x5, x28, #1
    mov x6, #0x2
    mov x7, #0x1
.Ld4_148:
    str x5, [sp]
    str x6, [sp, #0x80]
    str x7, [sp, #0x100]
    mov x8, #0x1
    str x8, [sp, #0x180]
    mov x21, #0x1
    mov x22, #0x1
    mov x23, #0x1
    mov x24, #0x1
    subs x28, x27, x20
    b.lt .Ld4_1b8
    b.eq .Ld4_1cc
    mov x0, sp
    mov x1, x21
    mov x2, x28
    bl .Ld4_564
    mov x21, x0
    add x0, sp, #0x100
    mov x1, x23
    mov x2, x28
    bl .Ld4_564
    mov x23, x0
    add x0, sp, #0x180
    mov x1, x24
    mov x2, x28
    bl .Ld4_564
    mov x24, x0
    b .Ld4_1cc
.Ld4_1b8:
    neg x2, x28
    add x0, sp, #0x80
    mov x1, x22
    bl .Ld4_564
    mov x22, x0
.Ld4_1cc:
    cmp x20, #0x0
    b.lt .Ld4_1f0
    b.eq .Ld4_230
    add x0, sp, #0x80
    mov x1, x22
    mov x2, x20
    bl .Ld4_678
    mov x22, x0
    b .Ld4_230
.Ld4_1f0:
    neg x28, x20
    mov x0, sp
    mov x1, x21
    mov x2, x28
    bl .Ld4_678
    mov x21, x0
    add x0, sp, #0x100
    mov x1, x23
    mov x2, x28
    bl .Ld4_678
    mov x23, x0
    add x0, sp, #0x180
    mov x1, x24
    mov x2, x28
    bl .Ld4_678
    mov x24, x0
.Ld4_230:
    add x0, sp, #0x200
    mov x1, sp
    mov x2, x21
    add x3, sp, #0x100
    mov x4, x23
    bl .Ld4_730
    mov x1, x0
    add x0, sp, #0x200
    add x2, sp, #0x80
    mov x3, x22
    bl .Ld4_6e8
    cmp x0, #0x0
    b.gt .Ld4_26c
    b.lt .Ld4_288
    cbz x25, .Ld4_288
.Ld4_26c:
    add x0, sp, #0x80
    mov x1, x22
    mov x2, #0xa
    bl .Ld4_634
    mov x22, x0
    add x20, x20, #0x1
    b .Ld4_230
.Ld4_288:
    mov x26, #0x0
.Ld4_28c:
    mov x0, sp
    mov x1, x21
    mov x2, #0xa
    bl .Ld4_634
    mov x21, x0
    add x0, sp, #0x100
    mov x1, x23
    mov x2, #0xa
    bl .Ld4_634
    mov x23, x0
    add x0, sp, #0x180
    mov x1, x24
    mov x2, #0xa
    bl .Ld4_634
    mov x24, x0
    mov x27, #0x0
.Ld4_2cc:
    mov x0, sp
    mov x1, x21
    add x2, sp, #0x80
    mov x3, x22
    bl .Ld4_6e8
    cmp x0, #0x0
    b.lt .Ld4_308
    mov x0, sp
    mov x1, x21
    add x2, sp, #0x80
    mov x3, x22
    bl .Ld4_79c
    mov x21, x0
    add x27, x27, #0x1
    b .Ld4_2cc
.Ld4_308:
    mov x0, sp
    mov x1, x21
    add x2, sp, #0x180
    mov x3, x24
    bl .Ld4_6e8
    mov x28, #0x0
    cmp x0, #0x0
    b.lt .Ld4_330
    b.gt .Ld4_334
    cbz x25, .Ld4_334
.Ld4_330:
    mov x28, #0x1
.Ld4_334:
    add x0, sp, #0x200
    mov x1, sp
    mov x2, x21
    add x3, sp, #0x100
    mov x4, x23
    bl .Ld4_730
    mov x1, x0
    add x0, sp, #0x200
    add x2, sp, #0x80
    mov x3, x22
    bl .Ld4_6e8
    cmp x0, #0x0
    b.gt .Ld4_370
    b.lt .Ld4_374
    cbz x25, .Ld4_374
.Ld4_370:
    orr x28, x28, #0x2
.Ld4_374:
    cbz x28, .Ld4_3dc
    cmp x28, #0x1
    b.eq .Ld4_3c8
    cmp x28, #0x2
    b.eq .Ld4_3c4
    add x0, sp, #0x200
    mov x1, sp
    mov x2, x21
    mov x3, sp
    mov x4, x21
    bl .Ld4_730
    mov x1, x0
    add x0, sp, #0x200
    add x2, sp, #0x80
    mov x3, x22
    bl .Ld4_6e8
    cmp x0, #0x0
    b.lt .Ld4_3c8
    b.gt .Ld4_3c4
    tbz w27, #0x0, .Ld4_3c8
.Ld4_3c4:
    add x27, x27, #0x1
.Ld4_3c8:
    add x4, sp, #0x280
    add w5, w27, #0x30
    strb w5, [x4, x26]
    add x26, x26, #0x1
    b .Ld4_3f0
.Ld4_3dc:
    add x4, sp, #0x280
    add w5, w27, #0x30
    strb w5, [x4, x26]
    add x26, x26, #0x1
    b .Ld4_28c
.Ld4_3f0:
    sub x20, x20, #0x1
    add x10, sp, #0x280
    cmn x20, #0x4
    b.lt .Ld4_4b0
    cmp x20, #0xe
    b.gt .Ld4_4b0
    cmp x20, #0x0
    b.lt .Ld4_468
    add x11, x20, #0x1
    mov x12, #0x0
.Ld4_418:
    cmp x12, x11
    b.hs .Ld4_440
    cmp x12, x26
    b.hs .Ld4_430
    ldrb w4, [x10, x12]
    b .Ld4_434
.Ld4_430:
    mov w4, #0x30
.Ld4_434:
    strb w4, [x19], #0x1
    add x12, x12, #0x1
    b .Ld4_418
.Ld4_440:
    cmp x11, x26
    b.hs .Ld4_540
    mov w4, #0x2e
    strb w4, [x19], #0x1
.Ld4_450:
    cmp x12, x26
    b.hs .Ld4_540
    ldrb w4, [x10, x12]
    strb w4, [x19], #0x1
    add x12, x12, #0x1
    b .Ld4_450
.Ld4_468:
    mov w4, #0x30
    strb w4, [x19], #0x1
    mov w4, #0x2e
    strb w4, [x19], #0x1
    neg x11, x20
    sub x11, x11, #0x1
.Ld4_480:
    cbz x11, .Ld4_494
    mov w4, #0x30
    strb w4, [x19], #0x1
    sub x11, x11, #0x1
    b .Ld4_480
.Ld4_494:
    mov x12, #0x0
.Ld4_498:
    cmp x12, x26
    b.hs .Ld4_540
    ldrb w4, [x10, x12]
    strb w4, [x19], #0x1
    add x12, x12, #0x1
    b .Ld4_498
.Ld4_4b0:
    ldrb w4, [x10]
    strb w4, [x19], #0x1
    cmp x26, #0x1
    b.ls .Ld4_4e4
    mov w4, #0x2e
    strb w4, [x19], #0x1
    mov x12, #0x1
.Ld4_4cc:
    cmp x12, x26
    b.hs .Ld4_4e4
    ldrb w4, [x10, x12]
    strb w4, [x19], #0x1
    add x12, x12, #0x1
    b .Ld4_4cc
.Ld4_4e4:
    mov w4, #0x65
    strb w4, [x19], #0x1
    cmp x20, #0x0
    b.lt .Ld4_4fc
    mov w4, #0x2b
    b .Ld4_504
.Ld4_4fc:
    mov w4, #0x2d
    neg x20, x20
.Ld4_504:
    strb w4, [x19], #0x1
    mov x11, #0x64
    cmp x20, x11
    b.lo .Ld4_524
    udiv x12, x20, x11
    msub x20, x12, x11, x20
    add w4, w12, #0x30
    strb w4, [x19], #0x1
.Ld4_524:
    mov x11, #0xa
    udiv x12, x20, x11
    msub x20, x12, x11, x20
    add w4, w12, #0x30
    strb w4, [x19], #0x1
    add w4, w20, #0x30
    strb w4, [x19], #0x1
.Ld4_540:
    mov x0, x19
    add sp, sp, #0x2a0
    ldp x27, x28, [sp, #0x50]
    ldp x25, x26, [sp, #0x40]
    ldp x23, x24, [sp, #0x30]
    ldp x21, x22, [sp, #0x20]
    ldp x19, x20, [sp, #0x10]
    ldp x29, x30, [sp], #0x60
    ret
.Ld4_564:
    cbz x2, .Ld4_62c
    lsr x3, x2, #6
    and x4, x2, #0x3f
    cbnz x4, .Ld4_5b4
    add x5, x1, x3
    mov x6, x1
.Ld4_57c:
    subs x6, x6, #0x1
    b.lt .Ld4_594
    ldr x7, [x0, x6, lsl #3]
    add x8, x6, x3
    str x7, [x0, x8, lsl #3]
    b .Ld4_57c
.Ld4_594:
    mov x6, #0x0
.Ld4_598:
    cmp x6, x3
    b.hs .Ld4_5ac
    str xzr, [x0, x6, lsl #3]
    add x6, x6, #0x1
    b .Ld4_598
.Ld4_5ac:
    mov x0, x5
    ret
.Ld4_5b4:
    mov x9, #0x40
    sub x9, x9, x4
    add x5, x1, x3
    sub x6, x1, #0x1
    ldr x7, [x0, x6, lsl #3]
    lsr x8, x7, x9
    cbz x8, .Ld4_5d8
    str x8, [x0, x5, lsl #3]
    add x5, x5, #0x1
.Ld4_5d8:
    cbz x6, .Ld4_604
    sub x10, x6, #0x1
    ldr x11, [x0, x10, lsl #3]
    lsl x7, x7, x4
    lsr x12, x11, x9
    orr x7, x7, x12
    add x8, x6, x3
    str x7, [x0, x8, lsl #3]
    mov x7, x11
    mov x6, x10
    b .Ld4_5d8
.Ld4_604:
    lsl x7, x7, x4
    str x7, [x0, x3, lsl #3]
    mov x6, #0x0
.Ld4_610:
    cmp x6, x3
    b.hs .Ld4_624
    str xzr, [x0, x6, lsl #3]
    add x6, x6, #0x1
    b .Ld4_610
.Ld4_624:
    mov x0, x5
    ret
.Ld4_62c:
    mov x0, x1
    ret
.Ld4_634:
    mov x3, #0x0
    mov x4, #0x0
.Ld4_63c:
    cmp x4, x1
    b.hs .Ld4_664
    ldr x5, [x0, x4, lsl #3]
    mul x6, x5, x2
    umulh x7, x5, x2
    adds x6, x6, x3
    adc x3, x7, xzr
    str x6, [x0, x4, lsl #3]
    add x4, x4, #0x1
    b .Ld4_63c
.Ld4_664:
    cbz x3, .Ld4_670
    str x3, [x0, x1, lsl #3]
    add x1, x1, #0x1
.Ld4_670:
    mov x0, x1
    ret
.Ld4_678:
    stp x29, x30, [sp, #-0x20]!
    stp x19, x20, [sp, #0x10]
    mov x19, x0
    mov x20, x2
    mov x0, x1
.Ld4_68c:
    cmp x20, #0x1b
    b.lt .Ld4_6b8
    mov x2, #0x79d
    movk x2, #0xfa10, lsl #16
    movk x2, #0xc793, lsl #32
    movk x2, #0x6765, lsl #48
    mov x1, x0
    mov x0, x19
    bl .Ld4_634
    sub x20, x20, #0x1b
    b .Ld4_68c
.Ld4_6b8:
    cbz x20, .Ld4_6dc
    mov x2, #0x1
    mov x3, #0x5
.Ld4_6c4:
    mul x2, x2, x3
    subs x20, x20, #0x1
    b.ne .Ld4_6c4
    mov x1, x0
    mov x0, x19
    bl .Ld4_634
.Ld4_6dc:
    ldp x19, x20, [sp, #0x10]
    ldp x29, x30, [sp], #0x20
    ret
.Ld4_6e8:
    cmp x1, x3
    b.lo .Ld4_720
    b.hi .Ld4_728
    mov x4, x1
.Ld4_6f8:
    subs x4, x4, #0x1
    b.lt .Ld4_718
    ldr x5, [x0, x4, lsl #3]
    ldr x6, [x2, x4, lsl #3]
    cmp x5, x6
    b.lo .Ld4_720
    b.hi .Ld4_728
    b .Ld4_6f8
.Ld4_718:
    mov x0, #0x0
    ret
.Ld4_720:
    mov x0, #-0x1
    ret
.Ld4_728:
    mov x0, #0x1
    ret
.Ld4_730:
    cmp x2, x4
    csel x5, x2, x4, hs
    mov x6, #0x0
    mov x10, #0x0
.Ld4_740:
    cmp x6, x5
    b.hs .Ld4_788
    mov x7, #0x0
    cmp x6, x2
    b.hs .Ld4_758
    ldr x7, [x1, x6, lsl #3]
.Ld4_758:
    mov x8, #0x0
    cmp x6, x4
    b.hs .Ld4_768
    ldr x8, [x3, x6, lsl #3]
.Ld4_768:
    adds x9, x7, x8
    cset x11, hs
    adds x9, x9, x10
    cset x12, hs
    orr x10, x11, x12
    str x9, [x0, x6, lsl #3]
    add x6, x6, #0x1
    b .Ld4_740
.Ld4_788:
    cbz x10, .Ld4_794
    str x10, [x0, x5, lsl #3]
    add x5, x5, #0x1
.Ld4_794:
    mov x0, x5
    ret
.Ld4_79c:
    mov x4, #0x0
    mov x5, #0x0
.Ld4_7a4:
    cmp x5, x1
    b.hs .Ld4_7e0
    ldr x6, [x0, x5, lsl #3]
    mov x7, #0x0
    cmp x5, x3
    b.hs .Ld4_7c0
    ldr x7, [x2, x5, lsl #3]
.Ld4_7c0:
    subs x8, x6, x7
    cset x9, lo
    subs x8, x8, x4
    cset x10, lo
    orr x4, x9, x10
    str x8, [x0, x5, lsl #3]
    add x5, x5, #0x1
    b .Ld4_7a4
.Ld4_7e0:
    cmp x1, #0x1
    b.ls .Ld4_7fc
    sub x5, x1, #0x1
    ldr x6, [x0, x5, lsl #3]
    cbnz x6, .Ld4_7fc
    mov x1, x5
    b .Ld4_7e0
.Ld4_7fc:
    mov x0, x1
    ret
