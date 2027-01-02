// SPDX-License-Identifier: MIT
// Linux and Darwin ARM64 socket operations. Existing accept, send, close and listener
// helpers remain in codegen.lm. x2 = operation, x3 = allocator for recv.
.text
.p2align 2
    cmp x2, #1
    b.eq .Lconnect
    cmp x2, #4
    b.eq .Lrecv
    // waitReadable(fd, milliseconds). ppoll takes a timespec, not a
    // millisecond count. Negative fds and infinite waits are invalid.
    orr x4, x0, x1
    lsr x4, x4, #31
    cbnz x4, .Linvalid
    sub sp, sp, #32
    orr x0, x0, #0x100000000 // pollfd.events = POLLIN
    str x0, [sp]
.ifdef LUMA_DARWIN
    mov x2, x1
    mov x1, #1
    mov x0, sp
    mov x16, #230              // poll
    svc #0x80
    cneg x0, x0, cs
.else
    mov x4, #1000
    udiv x5, x1, x4
    msub x6, x5, x4, x1
    mul x6, x6, x4
    mul x6, x6, x4
    stp x5, x6, [sp, #16]
    mov x0, sp
    mov x1, #1
    add x2, sp, #16
    mov x3, #0
    mov x4, #8
    mov x8, #73
    svc #0
.endif
    ldrh w1, [sp, #6]
    add sp, sp, #32
    tbnz w1, #5, .Linvalid // POLLNVAL
    ret
.Linvalid:
    mov x0, #-22
    ret

.Lconnect:
    // emitA64ListenAddress already parsed the IPv4 address into w9.
    lsr x10, x1, #16
    cbnz x10, .Linvalid
    sub sp, sp, #16
    mov w0, #2
.ifdef LUMA_DARWIN
    mov w10, #0x0210           // sin_len = 16, sin_family = AF_INET
    strh w10, [sp]
.else
    strh w0, [sp]
.endif
    rev16 w1, w1
    strh w1, [sp, #2]
    str w9, [sp, #4]
    str xzr, [sp, #8]
    mov x1, #1
    mov x2, #0
.ifdef LUMA_DARWIN
    mov x16, #97
    svc #0x80
    cneg x0, x0, cs
.else
    mov x8, #198
    svc #0
.endif
    tbnz x0, #63, .Ldone
    mov x9, x0
    mov x1, sp
    mov x2, #16
.ifdef LUMA_DARWIN
    mov x16, #98
    svc #0x80
    cneg x0, x0, cs
.else
    mov x8, #203
    svc #0
.endif
    mov x10, x0
    mov x0, x9
    cbz x10, .Ldone
.ifdef LUMA_DARWIN
    mov x16, #6
    svc #0x80
    cneg x0, x0, cs
.else
    mov x8, #57
    svc #0
.endif
    mov x0, x10
.Ldone:
    add sp, sp, #16
    ret

.Lrecv:
    cbz x1, .Lempty
    lsr x4, x1, #31
    cbnz x4, .Lempty
    stp x29, x30, [sp, #-32]!
    stp x0, x1, [sp, #16]
    add x0, x1, #1
    blr x3
    mov x1, x0
    ldp x0, x2, [sp, #16]
    ldp x29, x30, [sp], #32
    cbz x1, .Lempty
    mov x3, #0
    mov x4, #0
    mov x5, #0
.ifdef LUMA_DARWIN
    // Darwin also returns a result in x1. Keep the buffer across recvfrom.
    str x1, [sp, #-16]!
    mov x16, #29
    svc #0x80
    ldr x1, [sp], #16
    cneg x0, x0, cs
.else
    mov x8, #207
    svc #0
.endif
    tbnz x0, #63, .Lempty
    strb wzr, [x1, x0]
    mov x0, x1
    ret
.Lempty:
    adr x0, .Lnul
    ret
.Lnul: .word 0
