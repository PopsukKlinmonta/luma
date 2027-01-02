// Which optional instructions does this processor have?
//
// HWCAP name, os: defines a routine
//   x8 = address of a saved word that starts as zero -> x9 = AT_HWCAP bits
//   Bit 63 is set as well, or bit 62 if the system does not say. Clobbers x8 and x10 only.
// Apple silicon has everything that is used here. Linux lists the features in /proc/self/auxv.
.macro HWCAP name, os
\name:
    ldr x9, [x8]
    cbz x9, 1f
    ret
1:  mov x9, #-1
    cmp \os, #1
    b.eq 5f
    mov x9, #1 << 62
    cbnz \os, 5f
    stp x0, x1, [sp, #-48]!
    stp x2, x3, [sp, #16]
    stp x8, x11, [sp, #32]
    sub sp, sp, #512
    mov x0, #-100
    adr x1, \name\()_path
    mov x2, #0x80000            // O_CLOEXEC
    mov x3, #0
    mov x8, #56                 // openat
    svc #0
    tbnz x0, #63, 4f
    mov x10, x0
    mov x1, sp
    mov x2, #512
    mov x8, #63                 // read
    svc #0
    mov x11, x0
    mov x0, x10
    mov x8, #57                 // close
    svc #0
    mov x10, sp
2:  subs x11, x11, #16
    b.lt 4f
    ldp x0, x1, [x10], #16
    cbz x0, 4f
    cmp x0, #16                 // AT_HWCAP
    b.ne 2b
    orr x9, x1, #1 << 63
4:  add sp, sp, #512
    ldp x8, x11, [sp, #32]
    ldp x2, x3, [sp, #16]
    ldp x0, x1, [sp], #48
5:  str x9, [x8]
    ret
\name\()_path:
    .asciz "/proc/self/auxv"
    .p2align 2
.endm
.equ HWCAP_BIT_AES, 3
.equ HWCAP_BIT_SHA1, 5
.equ HWCAP_BIT_SHA2, 6
.equ HWCAP_BIT_SHA3, 17
.equ HWCAP_BIT_SHA512, 21
.equ HWCAP_BIT_UNKNOWN, 62
