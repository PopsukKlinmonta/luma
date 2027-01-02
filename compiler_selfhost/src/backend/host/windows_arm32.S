// SPDX-License-Identifier: GPL-3.0-or-later
// Windows Thumb-2. r3 = IR operation, r12 = kernel32 IAT, r0..r2 = inputs.
.syntax unified
.thumb
.text
.macro api n
    ldr r12, [r4, #(4*\n)]
    blx r12
.endm
    push {r4-r8,r10,r11,lr}
    mov r11, sp
    mov r4, r12
    mov r5, r0
    mov r6, r1
    mov r7, r2
    mov r8, r3
    bic r12, r11, #7
    mov sp, r12
    sub sp, #128
    cmp r3, #45
    bls .Largs
    cmp r3, #47
    bls .Lfile
    cmp r3, #49
    beq .Lline
    cmp r3, #73
    beq .Lexists
    cmp r3, #77
    beq .Lexec
    subs r3, #65
    ldr r12, [r4, r3, lsl #2]
    movs r1, #0
    blx r12
    cmp r0, #1
    sbc r0, r0, r0
    b .Ldone
.Lexists:
    api 8
    adds r0, #1
    it ne
    movne r0, #1
    b .Ldone
.Lerror:
    mvn r0, #0
.Ldone:
    mov sp, r11
    pop {r4-r8,r10,r11,pc}

.Lfile:
    movs r1, #128
    movs r3, #0
    str r1, [sp, #4]
    str r3, [sp, #8]
    movs r2, #5
    mov r1, #0x80000000
    movs r5, #3
    cmp r8, #46
    beq .Lopen
    movs r2, #0
    mov r1, #0x40000000
    movs r5, #2
.Lopen:
    str r5, [sp]
    api 3
    cmn r0, #1
    beq .Lerror
    mov r5, r0
    mov r1, r6
    mov r2, r7
    movs r3, #0
    str r3, [sp]
    str r3, [sp, #4]
    add r3, sp, #4
    cmp r8, #46
    beq .Lreader
    api 2
    cbz r0, .Lfailed
    b .Lclose
.Lreader:
    api 4
    cbnz r0, .Lclose
    api 6
    cmp r0, #109
    beq .Lclose
.Lfailed:
    mvn r0, #0
    str r0, [sp, #4]
.Lclose:
    mov r0, r5
    api 5
    cmp r0, #0
    beq .Lerror
    ldr r0, [sp, #4]
    b .Ldone

.Lline:
    mvn r0, #9
    api 1
    mov r5, r0
    add r6, r4, #0x1000
    movs r7, #0
    str r7, [sp]
.Lread:
    mov r0, r5
    adds r1, r6, r7
    movs r2, #1
    add r3, sp, #4
    api 4
    cbz r0, .Leof
    ldr r0, [sp, #4]
    cbz r0, .Leof
    ldrb r0, [r6, r7]
    cmp r0, #10
    beq .Lnl
    adds r7, #1
    movw r0, #4095
    cmp r7, r0
    blo .Lread
    b .Lendline
.Lnl:
    cbz r7, .Lendline
    sub r0, r7, #1
    ldrb r0, [r6, r0]
    cmp r0, #13
    bne .Lendline
    subs r7, #1
.Lendline:
    movs r0, #0
    strb r0, [r6, r7]
    mov r0, r6
    b .Ldone
.Leof:
    cmp r7, #0
    bne .Lendline
    b .Ldone

.Largs:
    add r7, r4, #0x10000
    ldr r1, [r4, #0x400]
    cmp r1, #0
    bne .Lready
    api 7
    add r6, r4, #0x30000
    movs r1, #0
.Lskip:
    ldrb r2, [r0], #1
    cmp r2, #0
    beq .Lparsed
    cmp r2, #32
    beq .Lskip
    cmp r2, #9
    beq .Lskip
    cmp r1, #16384
    bhs .Lerror
    str r6, [r7, r1, lsl #2]
    adds r1, #1
    movs r3, #0
    mov r10, #0
.Lchar:
    cmp r2, #0
    beq .Llast
    cmp r2, #34
    beq .Lquote
    cmp r2, #92
    beq .Lslash
    mov r10, #0
    cmp r3, #0
    bne .Lcopy
    cmp r2, #32
    beq .Lend
    cmp r2, #9
    beq .Lend
.Lcopy:
    strb r2, [r6], #1
.Lnext:
    ldrb r2, [r0], #1
    b .Lchar
.Lslash:
    add r10, r10, #1
    b .Lcopy
.Lquote:
    sub r6, r6, r10, lsr #1
    tst r10, #1
    mov r10, #0
    beq .Ltoggle
    strb r2, [r6, #-1]
    b .Lnext
.Ltoggle:
    eor r3, r3, #1
    b .Lnext
.Lend:
    movs r2, #0
    strb r2, [r6], #1
    b .Lskip
.Llast:
    strb r2, [r6]
.Lparsed:
    str r1, [r4, #0x400]
.Lready:
    mov r0, r1
    cmp r8, #44
    beq .Ldone
    addw r0, r4, #0x408
    cmp r5, r1
    bhs .Ldone
    ldr r0, [r7, r5, lsl #2]
    b .Ldone

.Lexec:
    add r6, r4, #0x40000
    mov r0, r6
    movw r1, #32767
    api 17
    cmp r0, #0
    beq .Lerror
    movw r1, #32732
    cmp r0, r1
    bhi .Lerror
    subs r1, r1, r0
    adds r2, r6, r0
    adr r3, .Lsuffix
    movs r7, #15
.Lprefix:
    ldrb r0, [r3], #1
    strb r0, [r2], #1
    subs r7, #1
    bne .Lprefix
.Lcmd:
    ldrb r3, [r5], #1
    strb r3, [r2], #1
    cmp r3, #0
    beq .Lspawn
    subs r1, #1
    bne .Lcmd
    b .Lerror
.Lspawn:
    movs r0, #0
    movs r1, #92
.Lclear:
    subs r1, #4
    str r0, [sp, r1]
    bne .Lclear
    add r2, sp, #24
    add r3, sp, #92
    str r2, [sp, #16]
    str r3, [sp, #20]
    movs r1, #68
    str r1, [r2]
    mov r1, r6
    movs r2, #0
    movs r3, #0
    api 12
    cmp r0, #0
    beq .Lerror
    ldr r0, [sp, #96]
    api 5
    ldr r0, [sp, #92]
    mvn r1, #0
    api 13
    ldr r0, [sp, #92]
    add r1, sp, #108
    api 14
    mov r5, r0
    ldr r0, [sp, #92]
    api 5
    cmp r5, #0
    beq .Lerror
    ldr r0, [sp, #108]
    b .Ldone
    .balign 4
.Lsuffix:
    .asciz "\\cmd.exe /D /C "
