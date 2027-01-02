// SPDX-License-Identifier: MIT
// x0 = f64 bits. x1 = allocator for toString or null for print.
// tools/selfhost_arm64.py appends the full compiler's formatter at .Lformat.
.text
.p2align 2
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x1, [sp, #16]
    add x1, sp, #32
    bl .Lformat
    mov x9, x0
.Ldone:
    add x1, sp, #32
    sub x2, x9, x1
    ldr x3, [sp, #16]
    cbnz x3, .Lstring
    mov x0, #1
.ifdef LUMA_DARWIN
    mov x16, #4
    svc #0x80
.else
    mov x8, #64
    svc #0
.endif
    b .Lreturn
.Lstring:
    strb wzr, [x9]
    add x0, x2, #1
    blr x3
    add x1, sp, #32
    mov x2, x0
1:  ldrb w3, [x1], #1
    strb w3, [x2], #1
    cbnz w3, 1b
.Lreturn:
    ldp x29, x30, [sp], #64
    ret
.Lformat:
