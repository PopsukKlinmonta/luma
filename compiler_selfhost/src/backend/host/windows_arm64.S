// SPDX-License-Identifier: GPL-3.0-or-later
// Windows ARM64. x9 = IR operation, x10 = kernel32 IAT, x0..x2 = inputs.
.text
.macro api n
    ldr x16, [x19, #(8*\n)]
    blr x16
.endm
    stp x29, x30, [sp, #-256]!
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x10
    mov x20, x0
    mov x21, x1
    mov x22, x2
    mov x23, x9
    cmp w9, #45
    b.ls .Largs
    cmp w9, #47
    b.ls .Lfile
    cmp w9, #49
    b.eq .Lline
    cmp w9, #60
    b.eq .Lgrow
    cmp w9, #64
    b.eq .Lfree
    cmp w9, #73
    b.eq .Lexists
    cmp w9, #77
    b.eq .Lexec
    b.hi .Lalloc
    sub x9, x9, #65
    ldr x16, [x19, x9, lsl #3]
    mov x1, #0
    blr x16
    cmp w0, #0
    csetm x0, eq
    b .Ldone
.Lexists:
    api 8
    cmn w0, #1
    cset x0, ne
    b .Ldone
.Lerror:
    mov x0, #-1
.Ldone:
    ldp x19, x20, [sp, #16]
    ldp x21, x22, [sp, #32]
    ldp x23, x24, [sp, #48]
    ldp x29, x30, [sp], #256
    ret

.Lfree:
    cbz x0, .Ldone
    mov x1, #0
    mov x2, #0x8000
    api 16
    b .Ldone
.Lgrow:
    mov x24, #16
    cbz x22, .Lresize
    adds x24, x22, x22
    b.vs .Loom
.Lresize:
    lsl x1, x24, #3
    lsr x2, x1, #3
    cmp x2, x24
    b.ne .Loom
    b .Lmap
.Lalloc:
    cmp x0, #0
    b.gt .Lsize
    mov x0, #0
    mov x1, #0
    mov x2, #0
    b .Ldone
.Lsize:
    cmp w9, #100
    csel x21, xzr, x1, eq
    lsl x1, x0, x21
    lsr x2, x1, x21
    cmp x2, x0
    b.ne .Loom
.Lmap:
    mov x0, #0
    mov x2, #0x3000
    mov x3, #4
    api 15
    cbz x0, .Loom
    cmp x23, #60
    b.eq .LcopyWords
    mov x1, x20
    mov x2, x20
    b .Ldone
.LcopyWords:
    mov x22, x0
    mov x3, #0
.LcopyWord:
    cmp x3, x21
    b.hs .Lcopied
    ldr x4, [x20, x3, lsl #3]
    str x4, [x22, x3, lsl #3]
    add x3, x3, #1
    b .LcopyWord
.Lcopied:
    cbz x20, .Lresized
    mov x0, x20
    mov x1, #0
    mov x2, #0x8000
    api 16
.Lresized:
    mov x0, x22
    mov x1, x21
    mov x2, x24
    b .Ldone
.Loom:
    mov w0, #-12
    api 1
    cbz x0, .Loom_exit
    cmn x0, #1
    b.eq .Loom_exit
    adr x1, .Loom_msg
    mov w2, #21
    add x3, sp, #64
    mov x4, #0
    api 2
.Loom_exit:
    mov w0, #101
    api 0
.Loom_msg:
    .ascii "error: out of memory\n"
    .balign 4

.Lfile:
    cmp w9, #46
    mov w1, #0x80000000
    mov w2, #5
    mov w4, #3
    b.eq .Lopen
    mov w1, #0x40000000
    mov w2, #0
    mov w4, #2
.Lopen:
    mov x3, #0
    mov w5, #128
    mov x6, #0
    api 3
    cmn x0, #1
    b.eq .Lerror
    mov x20, x0
    mov x1, x21
    mov w2, w22
    add x3, sp, #64
    str wzr, [x3]
    mov x4, #0
    cmp x23, #46
    b.eq .Lreader
    api 2
    cbz w0, .Lfailed
    b .Lclose
.Lreader:
    api 4
    cbnz w0, .Lclose
    api 6
    cmp w0, #109
    b.eq .Lclose
.Lfailed:
    mov w1, #-1
    str w1, [sp, #64]
.Lclose:
    mov x0, x20
    api 5
    cbz w0, .Lerror
    ldrsw x0, [sp, #64]
    b .Ldone

.Lline:
    mov w0, #-10
    api 1
    mov x20, x0
    add x21, x19, #0x1000
    mov x22, #0
.Lread:
    mov x0, x20
    add x1, x21, x22
    mov w2, #1
    add x3, sp, #64
    mov x4, #0
    api 4
    cbz w0, .Leof
    ldr w1, [sp, #64]
    cbz w1, .Leof
    ldrb w1, [x21, x22]
    cmp w1, #10
    b.eq .Lnl
    add x22, x22, #1
    cmp x22, #4095
    b.lo .Lread
    b .Lendline
.Lnl:
    cbz x22, .Lendline
    sub x1, x22, #1
    ldrb w1, [x21, x1]
    cmp w1, #13
    b.ne .Lendline
    sub x22, x22, #1
.Lendline:
    strb wzr, [x21, x22]
    mov x0, x21
    b .Ldone
.Leof:
    cbnz x22, .Lendline
    mov x0, #0
    b .Ldone

.Largs:
    add x22, x19, #0x10000
    ldr w1, [x19, #0x400]
    cbnz w1, .Lready
    api 7
    add x21, x19, #0x30000
    mov w1, #0
.Lskip:
    ldrb w2, [x0], #1
    cbz w2, .Lparsed
    cmp w2, #32
    b.eq .Lskip
    cmp w2, #9
    b.eq .Lskip
    cmp w1, #16384
    b.hs .Loom
    str x21, [x22, x1, lsl #3]
    add w1, w1, #1
    mov w3, #0
    mov w4, #0
.Lchar:
    cbz w2, .Llast
    cmp w2, #34
    b.eq .Lquote
    cmp w2, #92
    b.eq .Lslash
    mov w4, #0
    cbnz w3, .Lcopy
    cmp w2, #32
    b.eq .Lend
    cmp w2, #9
    b.eq .Lend
.Lcopy:
    strb w2, [x21], #1
.Lnext:
    ldrb w2, [x0], #1
    b .Lchar
.Lslash:
    add w4, w4, #1
    b .Lcopy
.Lquote:
    sub x21, x21, x4, lsr #1
    and w5, w4, #1
    mov w4, #0
    cbz w5, .Ltoggle
    strb w2, [x21, #-1]
    b .Lnext
.Ltoggle:
    eor w3, w3, #1
    b .Lnext
.Lend:
    strb wzr, [x21], #1
    b .Lskip
.Llast:
    strb wzr, [x21]
.Lparsed:
    str w1, [x19, #0x400]
.Lready:
    mov w0, w1
    cmp x23, #44
    b.eq .Ldone
    add x0, x19, #0x408
    cmp x20, x1
    b.hs .Ldone
    ldr x0, [x22, x20, lsl #3]
    b .Ldone

.Lexec:
    add x21, x19, #0x40000
    mov x0, x21
    mov w1, #32767
    api 17
    cbz w0, .Lerror
    mov w1, #32732
    cmp w0, w1
    b.hi .Lerror
    sub w1, w1, w0
    add x2, x21, x0
    adr x3, .Lsuffix
    ldp x4, x5, [x3]
    stp x4, x5, [x2]
    add x2, x2, #15
.Lcmd:
    ldrb w3, [x20], #1
    strb w3, [x2], #1
    cbz w3, .Lspawn
    subs w1, w1, #1
    b.ne .Lcmd
    b .Lerror
.Lspawn:
    // sp+0..15 are stack args. Store them below saved registers.
    sub sp, sp, #16
    add x0, sp, #80
    add x1, sp, #184
    stp x0, x1, [sp]
    mov w2, #104
    str x2, [x0]
    stp xzr, xzr, [x0, #8]
    stp xzr, xzr, [x0, #24]
    stp xzr, xzr, [x0, #40]
    stp xzr, xzr, [x0, #56]
    stp xzr, xzr, [x0, #72]
    stp xzr, xzr, [x0, #88]
    mov x0, #0
    mov x1, x21
    mov x2, #0
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x6, #0
    mov x7, #0
    api 12
    add sp, sp, #16
    cbz w0, .Lerror
    ldr x0, [sp, #176]
    api 5
    ldr x0, [sp, #168]
    mov w1, #-1
    api 13
    ldr x0, [sp, #168]
    add x1, sp, #192
    api 14
    mov w20, w0
    ldr x0, [sp, #168]
    api 5
    cbz w20, .Lerror
    ldrsw x0, [sp, #192]
    b .Ldone
.Lsuffix:
    .asciz "\\cmd.exe /D /C "
