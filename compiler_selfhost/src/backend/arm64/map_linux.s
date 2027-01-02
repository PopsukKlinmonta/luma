// SPDX-License-Identifier: MIT
// Map descriptor = {data, length, capacity}. A bucket is {hash, key, value}.
// Hash 0 marks an empty bucket, 1 a tombstone. Capacity is a power of two.
// x0 = descriptor, x1 = key or source, x2 = value or optional result,
// x3 = string key flag, x4 = operation (set/get/has/remove/clear/clone).
.text
.p2align 2
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    ldp x24, x25, [x19]
    ldr x26, [x19, #16]
    cmp x23, #4
    b.eq .Lclear
    b.hi .Lclone
    cbnz x23, .Lhash
    // Keep at least a quarter of the buckets available for new entries.
    sub x9, x26, x26, lsr #2
    cmp x25, x9
    b.lo .Lhash
    lsl x27, x26, #1
    cbnz x27, 1f
    mov x27, #16
1:  bl .Lallocate
    mov x28, x0
    cbz x26, .Lgrown
    sub x9, x27, #1
    mov x10, x24
    mov x11, x26
.Lrehash:
    ldr x12, [x10]
    cmp x12, #1
    b.ls 3f
    mov x13, x12
1:  and x13, x13, x9
    add x14, x13, x13, lsl #1
    add x14, x28, x14, lsl #3
    ldr x15, [x14]
    cbz x15, 2f
    add x13, x13, #1
    b 1b
2:  ldp x15, x16, [x10, #8]
    str x12, [x14]
    stp x15, x16, [x14, #8]
3:  add x10, x10, #24
    subs x11, x11, #1
    b.ne .Lrehash
    bl .Lrelease
.Lgrown:
    mov x24, x28
    mov x26, x27
    str x24, [x19]
    str x26, [x19, #16]
.Lhash:
    cbz x26, .Lmissing
    mov x27, x20
    cbz x22, 2f
    mov x27, #5381
    mov x9, x20
1:  ldrb w10, [x9], #1
    cbz w10, 2f
    add x27, x27, x27, lsl #5
    add x27, x27, x10
    b 1b
2:  eor x27, x27, x27, lsr #32
    eor x27, x27, x27, lsr #16
    cmp x27, #1
    add x9, x27, #2
    csel x27, x9, x27, ls
    sub x9, x26, #1
    mov x10, x27
    mov x11, x26
    mov x28, #0
.Lprobe:
    and x10, x10, x9
    add x12, x10, x10, lsl #1
    add x12, x24, x12, lsl #3
    ldr x13, [x12]
    cbz x13, .Lvacant
    cmp x13, #1
    b.ne 1f
    cmp x28, #0
    csel x28, x12, x28, eq
    b .Lnext
1:  cmp x13, x27
    b.ne .Lnext
    ldr x14, [x12, #8]
    cmp x14, x20
    b.eq .Lfound
    cbz x22, .Lnext
    mov x15, x20
2:  ldrb w16, [x14], #1
    ldrb w17, [x15], #1
    cmp w16, w17
    b.ne .Lnext
    cbnz w16, 2b
    b .Lfound
.Lnext:
    add x10, x10, #1
    subs x11, x11, #1
    b.ne .Lprobe
.Lvacant:
    cbnz x23, .Lmissing
    cmp x28, #0
    csel x12, x12, x28, eq
    str x27, [x12]
    stp x20, x21, [x12, #8]
    add x25, x25, #1
    str x25, [x19, #8]
    b .Ltrue
.Lmissing:
    cmp x23, #1
    b.ne .Lfalse
    stp xzr, xzr, [x21]
    mov x0, x21
    b .Lreturn
.Lfound:
    cbnz x23, 1f
    str x21, [x12, #16]
    b .Lfalse
1:  cmp x23, #2
    b.eq .Ltrue
    b.hi .Lremove
    mov x9, #1
    ldr x10, [x12, #16]
    stp x9, x10, [x21]
    mov x0, x21
    b .Lreturn
.Lremove:
    sub x25, x25, #1
    str x25, [x19, #8]
    add x11, x10, #1
    and x11, x11, x9
.Lrem_bs:
    add x13, x11, x11, lsl #1
    add x13, x24, x13, lsl #3
    ldr x14, [x13]
    cbz x14, .Lrem_done
    and x15, x14, x9
    sub x16, x10, x15
    and x16, x16, x9
    sub x17, x11, x15
    and x17, x17, x9
    cmp x16, x17
    b.hs .Lrem_nx
    ldp x15, x16, [x13, #8]
    str x14, [x12]
    stp x15, x16, [x12, #8]
    mov x10, x11
    mov x12, x13
.Lrem_nx:
    add x11, x11, #1
    and x11, x11, x9
    b .Lrem_bs
.Lrem_done:
    str xzr, [x12]
.Ltrue:
    mov x0, #1
    b .Lreturn
.Lclear:
    cbz x26, .Lempty
    bl .Lrelease
.Lempty:
    stp xzr, xzr, [x19]
    str xzr, [x19, #16]
    b .Lfalse
.Lclone:
    ldr x27, [x20, #16]
    cbz x27, .Lempty
    bl .Lallocate
    ldp x9, x10, [x20]
    stp x0, x10, [x19]
    str x27, [x19, #16]
1:  ldp x11, x12, [x9], #16
    ldr x13, [x9], #8
    stp x11, x12, [x0], #16
    str x13, [x0], #8
    subs x27, x27, #1
    b.ne 1b
.Lfalse:
    mov x0, #0
.Lreturn:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
.Lallocate:
    mov x0, #0
    mov x1, #24
    umulh x2, x27, x1
    cbnz x2, .Lerror
    mul x1, x27, x1
    mov x2, #3
.ifdef LUMA_DARWIN
    mov x3, #0x1002
.else
    mov x3, #34
.endif
    mov x4, #-1
    mov x5, #0
.ifdef LUMA_DARWIN
    mov x16, #197
    svc #0x80
    b.cs .Lerror
.else
    mov x8, #222
    svc #0
.endif
    cmp x0, #0
    b.lt .Lerror
    ret
.Lrelease:
    mov x0, x24
    mov x1, #24
    mul x1, x26, x1
.ifdef LUMA_DARWIN
    mov x16, #73
    svc #0x80
.else
    mov x8, #215
    svc #0
.endif
    ret
.Lerror:
    mov x0, #2
    adr x1, .Loom_msg
    mov x2, #21
.ifdef LUMA_DARWIN
    mov x16, #4
    svc #0x80
.else
    mov x8, #64
    svc #0
.endif
    mov x0, #101
.ifdef LUMA_DARWIN
    mov x16, #1
    svc #0x80
.else
    mov x8, #94
    svc #0
.endif
    brk #0
.Loom_msg:
    .ascii "error: out of memory\n"
    .balign 4
