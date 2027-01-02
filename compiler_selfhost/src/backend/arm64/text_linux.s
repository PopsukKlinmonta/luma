// SPDX-License-Identifier: MIT
// x0,x1,x2 = arguments, x3 = OP_TEXT suboperation, x4 = arena allocator.
// All scans stop at NUL. Do not cache lengths across user memory writes.
.text
.p2align 2
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    cbz x3, .Lconcat
    cmp x3, #2
    b.ls .Linteger
    cmp x3, #4
    b.eq .Ljoin
    cmp x3, #5
    b.eq .Ldirname
    cmp x3, #6
    b.eq .Lstarts
    cmp x3, #7
    b.eq .Lends
    cmp x3, #8
    b.eq .Lindex
    cmp x3, #9
    b.eq .Ltrim
    cmp x3, #10
    b.eq .Lreplace
    cmp x3, #11
    b.eq .Lsplit
    cmp x3, #15
    b.eq .Lbasename
    // slice(start, end)
    bl .Llen
    cmp x21, x0
    b.hi .Lzero
    cmp x20, x21
    b.hi .Lzero
    add x19, x19, x20
    sub x24, x21, x20
    b .Lsubstring

.Linteger:
    mov x0, #21
    blr x23
    add x1, x0, #20
    strb wzr, [x1]
    mov x2, #10
    cmp x22, #1
    b.ne 1f
    cmp x19, #0
    cneg x19, x19, lt
    cset x22, lt
    b 2f
1:  mov x22, #0
2:  udiv x3, x19, x2
    msub x4, x3, x2, x19
    add w4, w4, #'0'
    strb w4, [x1, #-1]!
    mov x19, x3
    cbnz x19, 2b
    cbz x22, 3f
    mov w4, #'-'
    strb w4, [x1, #-1]!
3:  mov x0, x1
    b .Ldone

.Lconcat:
    bl .Llen
    mov x24, x0
    mov x0, x20
    bl .Llen
    mov x25, x0
    mov x26, #0
    b .Lcombine
.Ljoin:
    ldrb w1, [x20]
    cbz w1, .Loriginal
    cmp w1, #'/'
    b.eq .Lsecond
    bl .LpathLength
    cbz x24, .Lsecond
    mov x0, x20
    bl .Llen
    mov x25, x0
    add x1, x19, x24
    ldurb w1, [x1, #-1]
    cmp w1, #'/'
    cset x26, ne
.Lcombine:
    add x0, x24, x25
    add x0, x0, x26
    add x0, x0, #1
    blr x23
    mov x1, x0
    mov x2, x19
    mov x3, x24
    bl .Lcopy
    cbz x26, 1f
    mov w4, #'/'
    strb w4, [x1], #1
1:  mov x2, x20
    mov x3, x25
    b .Lfinish
.Lsecond:
    mov x0, x20
    b .Ldone
.Loriginal:
    mov x0, x19
    b .Ldone
.Lbasename:
    bl .LpathLength
    mov x2, x24
1:  cbz x2, 2f
    sub x1, x2, #1
    ldrb w3, [x19, x1]
    cmp w3, #'/'
    b.eq 2f
    mov x2, x1
    b 1b
2:  add x19, x19, x2
    sub x24, x24, x2
    b .Lsubstring
.Ldirname:
    bl .LpathLength
1:  cbz x24, 2f
    sub x24, x24, #1
    ldrb w1, [x19, x24]
    cmp w1, #'/'
    b.ne 1b
    cbnz x24, .Lsubstring
    mov x24, #1
    b .Lsubstring
2:  adr x0, .Ldot
    b .Ldone
.LpathLength:
    mov x24, #0
1:  ldrb w1, [x19, x24]
    cbz w1, 2f
    add x24, x24, #1
    b 1b
2:  cmp x24, #1
    b.ls 3f
    add x1, x19, x24
    ldurb w1, [x1, #-1]
    cmp w1, #'/'
    b.ne 3f
    sub x24, x24, #1
    b 2b
3:  ret

.Lends:
    bl .Llen
    mov x24, x0
    mov x0, x20
    bl .Llen
    subs x24, x24, x0
    b.lo .Lzero
    add x19, x19, x24
.Lstarts:
    mov x1, x19
    bl .Lprefix
    b .Ldone
.Lindex:
    mov x24, #0
1:  add x1, x19, x24
    bl .Lprefix
    cbnz x0, 2f
    ldrb w3, [x19, x24]
    add x24, x24, #1
    cbnz w3, 1b
    mov x24, #-1
2:  mov x0, x24
    b .Ldone

.Ltrim:
    bl .Llen
    mov x24, x0
1:  cbz x24, .Lsubstring
    ldrb w1, [x19]
    bl .Lspace
    b.ne 2f
    add x19, x19, #1
    sub x24, x24, #1
    b 1b
2:  add x1, x19, x24
    ldurb w1, [x1, #-1]
    bl .Lspace
    b.ne .Lsubstring
    sub x24, x24, #1
    b 2b
.Lspace:
    cmp w1, #32
    ccmp w1, #9, #4, ne
    ccmp w1, #10, #4, ne
    ccmp w1, #13, #4, ne
    ret

// Count bytes first, then copy non-overlapping matches into a new string.
.Lreplace:
    mov x0, x20
    bl .Llen
    cbz x0, .Loriginal
    mov x25, x0
    mov x0, x21
    bl .Llen
    mov x26, x0
    mov x24, #0
    mov x22, x19
1:  ldrb w1, [x22]
    cbz w1, 3f
    mov x1, x22
    bl .Lprefix
    cbz x0, 2f
    add x22, x22, x25
    add x24, x24, x26
    b 1b
2:  add x22, x22, #1
    add x24, x24, #1
    b 1b
3:  add x0, x24, #1
    blr x23
    mov x22, x0
    mov x24, x0
4:  ldrb w1, [x19]
    cbz w1, 6f
    mov x1, x19
    bl .Lprefix
    cbz x0, 5f
    mov x1, x24
    mov x2, x21
    mov x3, x26
    bl .Lcopy
    mov x24, x1
    add x19, x19, x25
    b 4b
5:  ldrb w1, [x19], #1
    strb w1, [x24], #1
    b 4b
6:  strb wzr, [x24]
    mov x0, x22
    b .Ldone

// Read one part, then update the caller-owned cursor. The final part may
// be empty. An empty delimiter splits one byte at a time.
.Lsplit:
    mov x21, x19
    ldr x19, [x21]
    mov x24, #0
    ldrb w1, [x20]
    cbnz w1, 1f
    ldrb w1, [x19]
    cbz w1, 3f
    // Empty separator splits on UTF-8 units, capped by remaining bytes.
    mov x2, #1
    cmp w1, #0xc0
    cinc x2, x2, hs
    cmp w1, #0xe0
    cinc x2, x2, hs
    cmp w1, #0xf0
    cinc x2, x2, hs
5:  add x24, x24, #1
    ldrb w1, [x19, x24]
    cbz w1, 3f
    cmp x24, x2
    b.lo 5b
    add x1, x19, x24
    b 4f
1:  ldrb w1, [x19, x24]
    cbz w1, 3f
    add x1, x19, x24
    bl .Lprefix
    cbnz x0, 2f
    add x24, x24, #1
    b 1b
2:  add x1, x1, x2
    b 4f
3:  mov x1, #0
4:  str x1, [x21]
.Lsubstring:
    add x0, x24, #1
    blr x23
    mov x1, x0
    mov x2, x19
    mov x3, x24
.Lfinish:
    bl .Lcopy
    strb wzr, [x1]
    b .Ldone
.Lzero:
    mov x0, #0
.Ldone:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
.Lcopy:
    cbz x3, 2f
1:  ldrb w4, [x2], #1
    strb w4, [x1], #1
    subs x3, x3, #1
    b.ne 1b
2:  ret
.Llen:
    mov x1, x0
    mov x0, #0
1:  ldrb w2, [x1, x0]
    cbz w2, 2f
    add x0, x0, #1
    b 1b
2:  ret
.Lprefix:
    mov x2, #0
1:  ldrb w3, [x20, x2]
    cbz w3, 2f
    ldrb w4, [x1, x2]
    cmp w3, w4
    add x2, x2, #1
    b.eq 1b
    mov x0, #0
    ret
2:  mov x0, #1
    ret
.Ldot: .asciz "."
.p2align 2
