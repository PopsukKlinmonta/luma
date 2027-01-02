# SPDX-License-Identifier: GPL-3.0-or-later
# Linux RV32 and RV64. a0 = path or command, a1 = IR operation, a2 = &argc.
.option norvc
.option norelax
.text
    li t0, 49
    beq a1, t0, .Lline
    li t0, 77
    beq a1, t0, .Lexec
    li t0, 76
    beq a1, t0, .Lchdir
    mv t0, a1
    mv a1, a0
    li a0, -100                     # AT_FDCWD
    li a2, 0
    li a7, 73
    beq t0, a7, .Lexists
    li a7, 74
    beq t0, a7, .Lmkdir
    li a7, 35                       # unlinkat
.Lcall:
    ecall
    ret
.Lchdir:
    li a7, 49
    j .Lcall
.Lmkdir:
    li a2, 493
    li a7, 34                       # mkdirat
    j .Lcall
.Lexists:
    li a3, 0
    li a7, 48                       # faccessat
    ecall
    seqz a0, a0
    ret

.Lline:
    addi t0, a2, 512                # line buffer in the ELF zero-fill page
    li t1, 3583
    add t1, t1, t0
    mv a1, t0
    li a2, 1
    li a7, 63
.Lread:
    li a0, 0
    ecall
    li t2, -4
    beq a0, t2, .Lread
    blez a0, .Leof
    lbu t2, 0(a1)
    li t3, 10
    beq t2, t3, .Lnl
    addi a1, a1, 1
    bltu a1, t1, .Lread
    j .Lendline
.Lnl:
    beq a1, t0, .Lendline
    lbu t2, -1(a1)
    li t3, 13
    bne t2, t3, .Lendline
    addi a1, a1, -1
.Lendline:
    sb zero, 0(a1)
    mv a0, t0
    ret
.Leof:
    li a0, 0
    bne a1, t0, .Lendline
    ret

.Lexec:
    mv t0, a0
    mv t1, a2
    li a0, 17                       # SIGCHLD
    li a1, 0
    li a2, 0
    li a3, 0
    li a4, 0
    li a7, 220                      # clone
    ecall
    bltz a0, .Lerror
    beqz a0, .Lchild
    mv t0, a0
    .if RV64
    addi sp, sp, -16
.Lwait:
    mv a0, t0
    mv a1, sp
    li a2, 0
    li a3, 0
    li a7, 260                      # wait4
    ecall
    li t1, -4
    beq a0, t1, .Lwait
    lw a1, 0(sp)
    addi sp, sp, 16
    bltz a0, .Lerror
    andi a0, a1, 127
    bnez a0, .Lsignal
    srli a0, a1, 8
    andi a0, a0, 255
    ret
.Lsignal:
    addi a0, a0, 128
    ret
    .else
    # RV32 has no wait4. waitid returns si_code and si_status directly.
    addi sp, sp, -128
.Lwait:
    li a0, 1                        # P_PID
    mv a1, t0
    mv a2, sp
    li a3, 4                        # WEXITED
    li a4, 0
    li a7, 95
    ecall
    li t1, -4
    beq a0, t1, .Lwait
    lw a1, 8(sp)
    lw a2, 20(sp)
    addi sp, sp, 128
    bltz a0, .Lerror
    li a0, 1                        # CLD_EXITED
    beq a0, a1, .Lstatus
    addi a2, a2, 128
.Lstatus:
    mv a0, a2
    ret
    .endif
.Lerror:
    li a0, -1
    ret
.Lchild:
    addi sp, sp, -48
    li t2, 0x6e69622f
    sw t2, 32(sp)
    li t2, 0x0068732f
    sw t2, 36(sp)
    li t2, 0x632d
    sw t2, 40(sp)
    addi a0, sp, 32                 # /bin/sh
    addi a1, sp, 40                 # -c
.if RV64
    sd a0, 0(sp)
    sd a1, 8(sp)
    sd t0, 16(sp)
    sd zero, 24(sp)
    ld a2, 0(t1)
    ld t2, 8(t1)
    addi a2, a2, 1
    slli a2, a2, 3
.else
    sw a0, 0(sp)
    sw a1, 4(sp)
    sw t0, 8(sp)
    sw zero, 12(sp)
    lw a2, 0(t1)
    lw t2, 4(t1)
    addi a2, a2, 1
    slli a2, a2, 2
.endif
    add a2, a2, t2                  # envp
    mv a1, sp
    li a7, 221                      # execve
    ecall
    li a0, 127
    li a7, 93
    ecall
