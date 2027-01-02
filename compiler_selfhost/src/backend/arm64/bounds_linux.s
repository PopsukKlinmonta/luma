// SPDX-License-Identifier: MIT
// x17 = helper minus HLP_OVERFLOW, x16 = location.
// Index errors also pass x30 = signed index and x29 = length.
.text
    sub sp, sp, #128
    mov x11, #2
    cmp x17, #5
    b.eq .Lpanic
    cmp x17, #4
    b.eq .Lbounds
    adr x1, .Loverflow
    cbz x17, .Lstatic
    adr x1, .Lshift
    cmp x17, #1
    b.eq .Lstatic
    adr x1, .Lzero
    cmp x17, #2
    b.eq .Lstatic
    adr x1, .Lindex
    b .Lstatic
.Lpanic:
    // The stub saved the dynamic message in x15. The suffix includes a newline.
    mov x0, x16
    bl .Lsize
    stp x16, x2, [sp, #32]
    mov x16, x15
    mov x11, #3
    adr x1, .Lpanic_text
.Lstatic:
    mov x0, x1
    bl .Lsize
    b .Lwrite
.Lbounds:
    mov x9, x30
    mov x10, #10
    add x1, sp, #128
    mov w0, #41
    strb w0, [x1, #-1]!
    mov x0, x29
    bl .Ldecimal
    adr x2, .Lend
    adr x3, .Llength
    bl .Lprepend
    cmp x9, #0
    cneg x0, x9, mi
    bl .Ldecimal
    tbz x9, #63, 1f
    mov w0, #45
    strb w0, [x1, #-1]!
1:  adr x2, .Llength
    adr x3, .Lprefix
    bl .Lprepend
    add x2, sp, #128
    sub x2, x2, x1
.Lwrite:
    stp x1, x2, [sp]
    mov x0, x16
    bl .Lsize
    stp x16, x2, [sp, #16]
    mov x0, #2
    mov x1, sp
    mov x2, x11
    mov x8, #66               // writev
    svc #0
    mov x0, #101
    mov x8, #94               // exit_group
    svc #0
    brk #0
.Lsize:
    mov x2, #0
1:  ldrb w3, [x0, x2]
    cbz w3, 2f
    add x2, x2, #1
    b 1b
2:  ret
.Ldecimal:
    udiv x2, x0, x10
    msub x3, x2, x10, x0
    add x3, x3, #48
    strb w3, [x1, #-1]!
    mov x0, x2
    cbnz x0, .Ldecimal
    ret
.Lprepend:
    ldrb w0, [x2, #-1]!
    strb w0, [x1, #-1]!
    cmp x2, x3
    b.ne .Lprepend
    ret
.Lprefix:
    .ascii "error: index out of bounds (index "
.Llength:
    .ascii ", length "
.Lend:
.Loverflow:
    .asciz "error: integer overflow"
.Lshift:
    .asciz "error: shift amount out of range"
.Lzero:
    .asciz "error: division by zero"
.Lindex:
    .asciz "error: index out of bounds"
.Lpanic_text:
    .asciz "error: panic: "
.Lnewline:
    .byte 10
.balign 4
