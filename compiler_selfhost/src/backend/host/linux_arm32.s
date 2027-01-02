// SPDX-License-Identifier: GPL-3.0-or-later
// Linux ARM EABI. r0 = path or command, r1 = IR operation, r2 = &argc.
.syntax unified
.arm
.text
    cmp r1, #49
    beq .Lline
    cmp r1, #77
    beq .Lexec
    cmp r1, #73
    beq .Lexists
    cmp r1, #74
    beq .Lmkdir
    cmp r1, #75
    moveq r7, #10                   // unlink
    movne r7, #12                   // chdir
.Lcall:
    svc 0
    bx lr
.Lmkdir:
    mov r7, #39
    movw r1, #493
    b .Lcall
.Lexists:
    mov r1, #0
    mov r7, #33                     // access
    svc 0
    cmp r0, #0
    moveq r0, #1
    movne r0, #0
    bx lr

.Lline:
    add r3, r2, #512                // line buffer in the ELF zero-fill page
    add r4, r2, #4096
    sub r4, r4, #1
    mov r1, r3
    mov r2, #1
    mov r7, #3
.Lread:
    mov r0, #0
    svc 0
    cmn r0, #4
    beq .Lread
    cmp r0, #0
    ble .Leof
    ldrb r0, [r1]
    cmp r0, #10
    beq .Lnl
    add r1, r1, #1
    cmp r1, r4
    blo .Lread
    b .Lendline
.Lnl:
    cmp r1, r3
    beq .Lendline
    ldrb r0, [r1, #-1]
    cmp r0, #13
    subeq r1, r1, #1
.Lendline:
    mov r0, #0
    strb r0, [r1]
    mov r0, r3
    bx lr
.Leof:
    mov r0, #0
    cmp r1, r3
    bne .Lendline
    bx lr

.Lexec:
    mov r4, r0
    mov r7, #2                      // fork
    svc 0
    cmp r0, #0
    blt .Lerror
    beq .Lchild
    mov r4, r0
    sub sp, sp, #8
.Lwait:
    mov r0, r4
    mov r1, sp
    mov r2, #0
    mov r3, #0
    mov r7, #114                    // wait4
    svc 0
    cmn r0, #4
    beq .Lwait
    ldr r1, [sp], #8
    cmp r0, #0
    blt .Lerror
    ands r0, r1, #127
    addne r0, r0, #128
    ubfxeq r0, r1, #8, #8
    bx lr
.Lerror:
    mvn r0, #0
    bx lr
.Lchild:
    ldm r2, {r0, r1}
    add r2, r1, r0, lsl #2
    add r2, r2, #4                  // envp
    adr r0, .Lshell
    adr r1, .Lflag
    mov r5, #0
    push {r0, r1, r4, r5}
    mov r1, sp
    mov r7, #11                     // execve
    svc 0
    mov r0, #127
    mov r7, #1
    svc 0
.Lshell:
    .asciz "/bin/sh"
.Lflag:
    .asciz "-c"
    .balign 4
