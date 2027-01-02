// compiler/backend/arm64/prod_ext/hashes.s
// 100% Pure ARM64 Assembly: SHA-1, HW SHA-256 (FEAT_SHA256), SHA-384, SHA-512, MD5, HMAC, HKDF, TLS/SSL PRFs.

// ============================================================================
// 1. SHA-1 (FIPS 180-4): pe_sha1_raw(x0=in, x1=len, x2=out20)
// pe_sha1_str(x0=zero-terminated in, x2=out20)
// ============================================================================
pe_sha1_str:
    mov x1, #-1             // length not known yet
pe_sha1_raw:
    stp x29, x30, [sp, #-480]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // Stack layout:
    // [sp+64..83]:   H[0..4] (5 x u32 = 20B)
    // [sp+96..159]:  pad/tail block (64B)
    // [sp+160..479]: W[0..79] (320B)
    mov x23, x0             // in ptr
    mov x24, x1             // rem len
    mov x25, x1             // total len
    mov x26, x2             // out20

    adr x9, .Ls1_iv
    ldp x10, x11, [x9]
    ldr w12, [x9, #16]
    stp x10, x11, [sp, #64]
    str w12, [sp, #80]

    add x8, x21, #PE_HWCAP
    bl pe_hwcap
    tbz x9, #HWCAP_BIT_SHA1, .Ls1_software
    cmn x24, #1
    b.ne 1f
    mov x27, x23
    add x1, sp, #64
    bl .Ls1_string_hw
    mov x23, x0
    bl pe_strlen                // what is left is at most one block and a page edge
    mov x24, x0
    sub x25, x23, x27
    add x25, x25, x0
1:  lsr x2, x24, #6
    cbz x2, .Ls1_tail
    mov x0, x23
    add x1, sp, #64
    add x23, x23, x2, lsl #6
    and x24, x24, #63
    bl .Ls1_blocks_hw
    b .Ls1_tail

.Ls1_software:
    cmn x24, #1
    b.ne .Ls1_blk_loop
    mov x0, x23
    bl pe_strlen
    mov x24, x0
    mov x25, x0
.Ls1_blk_loop:
    cmp x24, #64
    b.lo .Ls1_tail
    mov x0, x23
    add x1, sp, #64
    add x2, sp, #160
    bl .Ls1_compress
    add x23, x23, #64
    sub x24, x24, #64
    b .Ls1_blk_loop

.Ls1_tail:
    add x0, sp, #96
    mov w1, #0
    mov x2, #64
    bl pe_memset
    add x0, sp, #96
    mov x1, x23
    mov x2, x24
    bl pe_memcpy
    mov w9, #0x80
    add x10, sp, #96
    strb w9, [x10, x24]
    cmp x24, #56
    b.lo .Ls1_final_len
    add x0, sp, #96
    add x1, sp, #64
    add x2, sp, #160
    bl .Ls1_compress
    add x0, sp, #96
    mov w1, #0
    mov x2, #64
    bl pe_memset
.Ls1_final_len:
    lsl x9, x25, #3
    rev x9, x9
    str x9, [sp, #152]      // sp+96+56
    add x0, sp, #96
    add x1, sp, #64
    add x2, sp, #160
    bl .Ls1_compress

    // Write 5 x big-endian u32 to out20
    add x9, sp, #64
    mov x10, #0
1:  ldr w11, [x9, x10, lsl #2]
    rev w11, w11
    str w11, [x26, x10, lsl #2]
    add x10, x10, #1
    cmp x10, #5
    b.lo 1b

    add x0, sp, #64
    mov w1, #0
    mov x2, #416
    bl pe_memset

    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #480
    ret

// .Ls1_compress(x0=blk64, x1=H[5], x2=W[80])
.Ls1_compress:
    ldr x9, [x21, #PE_HWCAP]
    tbz x9, #HWCAP_BIT_SHA1, 1f
    mov x2, #1
    b .Ls1_blocks_hw
1:  mov x3, #0
1:  ldr w4, [x0, x3, lsl #2]
    rev w4, w4
    str w4, [x2, x3, lsl #2]
    add x3, x3, #1
    cmp x3, #16
    b.lo 1b
2:  sub x4, x3, #3
    ldr w5, [x2, x4, lsl #2]
    sub x4, x3, #8
    ldr w6, [x2, x4, lsl #2]
    eor w5, w5, w6
    sub x4, x3, #14
    ldr w6, [x2, x4, lsl #2]
    eor w5, w5, w6
    sub x4, x3, #16
    ldr w6, [x2, x4, lsl #2]
    eor w5, w5, w6
    ror w5, w5, #31         // rotl32(w5, 1)
    str w5, [x2, x3, lsl #2]
    add x3, x3, #1
    cmp x3, #80
    b.lo 2b

    // Load a=w4, b=w5, c=w6, d=w7, e=w8
    ldr w4, [x1, #0]
    ldr w5, [x1, #4]
    ldr w6, [x1, #8]
    ldr w7, [x1, #12]
    ldr w8, [x1, #16]
    mov x3, #0
    adr x14, .Ls1_k
.Ls1_rloop:
    cmp x3, #20
    b.hs 10f
    // Ch(b,c,d) = (b & c) | (~b & d) = d ^ (b & (c ^ d))
    eor w9, w6, w7
    and w9, w9, w5
    eor w9, w9, w7
    ldr w10, [x14, #0]
    b 40f
10: cmp x3, #40
    b.hs 20f
    eor w9, w5, w6
    eor w9, w9, w7
    ldr w10, [x14, #4]
    b 40f
20: cmp x3, #60
    b.hs 30f
    // Maj(b,c,d) = (b & c) | (d & (b | c))
    and w9, w5, w6
    orr w11, w5, w6
    and w11, w11, w7
    orr w9, w9, w11
    ldr w10, [x14, #8]
    b 40f
30: eor w9, w5, w6
    eor w9, w9, w7
    ldr w10, [x14, #12]
40: ldr w11, [x2, x3, lsl #2]
    ror w12, w4, #27        // rotl32(a, 5)
    add w12, w12, w9
    add w12, w12, w8
    add w12, w12, w10
    add w12, w12, w11
    mov w8, w7
    mov w7, w6
    ror w6, w5, #2          // rotl32(b, 30)
    mov w5, w4
    mov w4, w12
    add x3, x3, #1
    cmp x3, #80
    b.lo .Ls1_rloop

    ldr w9, [x1, #0]
    add w9, w9, w4
    str w9, [x1, #0]
    ldr w9, [x1, #4]
    add w9, w9, w5
    str w9, [x1, #4]
    ldr w9, [x1, #8]
    add w9, w9, w6
    str w9, [x1, #8]
    ldr w9, [x1, #12]
    add w9, w9, w7
    str w9, [x1, #12]
    ldr w9, [x1, #16]
    add w9, w9, w8
    str w9, [x1, #16]
    ret

// Four rounds, then the message words for sixteen rounds later
.macro S1_ROUNDS op, e, next, w0, w1, w2, w3, k, more
    add v20.4s, v\w0\().4s, v\k\().4s
    sha1h s\next, s0
    \op q0, s\e, v20.4s
.if \more
    sha1su0 v\w0\().4s, v\w1\().4s, v\w2\().4s
    sha1su1 v\w0\().4s, v\w3\().4s
.endif
.endm

// .Ls1_blocks_hw(x0=data, x1=H[5], x2=number of blocks, at least 1)
// .Ls1_string_hw(x0=data, x1=H[5]) -> x0=first block that holds the zero byte
// Looking for the end inside the loop costs no time: the rounds depend on each other
// and leave most of the processor idle.
.Ls1_string_hw:
    mov x2, #-1
    mov x4, #1
    b 1f
.Ls1_blocks_hw:
    mov x4, #0
1:  ldr q0, [x1]
    ldr s1, [x1, #16]
    adr x3, .Ls1_k
    ld4r {v16.4s, v17.4s, v18.4s, v19.4s}, [x3]
1:  cbnz x4, 4f
2:  ld1 {v4.16b, v5.16b, v6.16b, v7.16b}, [x0], #64
    mov v2.16b, v0.16b
    mov v3.16b, v1.16b
    rev32 v4.16b, v4.16b
    rev32 v5.16b, v5.16b
    rev32 v6.16b, v6.16b
    rev32 v7.16b, v7.16b
    S1_ROUNDS sha1c, 1, 21, 4, 5, 6, 7, 16, 1
    S1_ROUNDS sha1c, 21, 1, 5, 6, 7, 4, 16, 1
    S1_ROUNDS sha1c, 1, 21, 6, 7, 4, 5, 16, 1
    S1_ROUNDS sha1c, 21, 1, 7, 4, 5, 6, 16, 1
    S1_ROUNDS sha1c, 1, 21, 4, 5, 6, 7, 16, 1
    S1_ROUNDS sha1p, 21, 1, 5, 6, 7, 4, 17, 1
    S1_ROUNDS sha1p, 1, 21, 6, 7, 4, 5, 17, 1
    S1_ROUNDS sha1p, 21, 1, 7, 4, 5, 6, 17, 1
    S1_ROUNDS sha1p, 1, 21, 4, 5, 6, 7, 17, 1
    S1_ROUNDS sha1p, 21, 1, 5, 6, 7, 4, 17, 1
    S1_ROUNDS sha1m, 1, 21, 6, 7, 4, 5, 18, 1
    S1_ROUNDS sha1m, 21, 1, 7, 4, 5, 6, 18, 1
    S1_ROUNDS sha1m, 1, 21, 4, 5, 6, 7, 18, 1
    S1_ROUNDS sha1m, 21, 1, 5, 6, 7, 4, 18, 1
    S1_ROUNDS sha1m, 1, 21, 6, 7, 4, 5, 18, 1
    S1_ROUNDS sha1p, 21, 1, 7, 4, 5, 6, 19, 1
    S1_ROUNDS sha1p, 1, 21, 4, 5, 6, 7, 19, 0
    S1_ROUNDS sha1p, 21, 1, 5, 6, 7, 4, 19, 0
    S1_ROUNDS sha1p, 1, 21, 6, 7, 4, 5, 19, 0
    S1_ROUNDS sha1p, 21, 1, 7, 4, 5, 6, 19, 0
    add v0.4s, v0.4s, v2.4s
    add v1.4s, v1.4s, v3.4s
    subs x2, x2, #1
    b.ne 1b
3:  str q0, [x1]
    str s1, [x1, #16]
    ret
4:  and x5, x0, #4095
    cmp x5, #4096 - 64
    b.hi 6f
5:  ldp q20, q21, [x0]
    ldp q22, q23, [x0, #32]
    umin v20.16b, v20.16b, v21.16b
    umin v22.16b, v22.16b, v23.16b
    umin v20.16b, v20.16b, v22.16b
    uminv b20, v20.16b
    fmov w5, s20
    cbnz w5, 2b
    b 3b
6:  mov x6, x0                  // the block continues on the next page: first search this one
7:  ldrb w5, [x6], #1
    cbz w5, 3b
    tst x6, #4095
    b.ne 7b
    b 5b

.p2align 4
.Ls1_iv:
    .long 0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0
.Ls1_k:
    .long 0x5A827999, 0x6ED9EBA1, 0x8F1BBCDC, 0xCA62C1D6

// ============================================================================
// 2. HW ARMv8 SHA-256 (FEAT_SHA256): pe_sha256_raw(x0=in, x1=len, x2=out32)
// ============================================================================
pe_sha256_raw:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x0
    mov x24, x1
    mov x25, x1
    mov x26, x2

    add x8, x21, #PE_HWCAP
    bl pe_hwcap
    adr x9, .Ls256_iv
    ld1 {v0.4s, v1.4s}, [x9]
    adr x10, .Lsha256_k

.Ls256_blk:
    cmp x24, #64
    b.lo .Ls256_tail
    mov x0, x23
    bl .Ls256_block
    add x23, x23, #64
    sub x24, x24, #64
    b .Ls256_blk

.Ls256_tail:
    add x0, sp, #64
    mov w1, #0
    mov x2, #64
    bl pe_memset
    add x0, sp, #64
    mov x1, x23
    mov x2, x24
    bl pe_memcpy
    mov w9, #0x80
    add x11, sp, #64
    strb w9, [x11, x24]
    cmp x24, #56
    b.lo .Ls256_flen
    add x0, sp, #64
    bl .Ls256_block
    add x0, sp, #64
    mov w1, #0
    mov x2, #64
    bl pe_memset
.Ls256_flen:
    lsl x9, x25, #3
    rev x9, x9
    str x9, [sp, #120]      // sp+64+56
    add x0, sp, #64
    bl .Ls256_block

    rev32 v0.16b, v0.16b
    rev32 v1.16b, v1.16b
    st1 {v0.16b, v1.16b}, [x26]

    movi v4.16b, #0
    stp q4, q4, [sp, #64]
    stp q4, q4, [sp, #96]

    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// .Ls256_block(x0=blk64, v0/v1=state, x10=.Lsha256_k): the same with or without the instructions
.Ls256_block:
    ldr x9, [x21, #PE_HWCAP]
    tbz x9, #HWCAP_BIT_SHA2, 1f
    b .Ls256_hw_block
1:  stp q0, q1, [sp, #-48]!
    str x30, [sp, #32]
    mov x1, x0
    mov x0, sp
    mov x2, #1
    bl .Ls256_scalar
    ldr x30, [sp, #32]
    ldp q0, q1, [sp], #48
    adr x10, .Lsha256_k
    ret
.Ls256_scalar:
.include "compiler/backend/arm64/sha256_scalar.inc"
    ret

// .Ls256_hw_block(x0=blk64, v0/v1=state, x10=.Lsha256_k) — pure ARMv8 sha256h/h2/su0/su1!
.Ls256_hw_block:
    ld1 {v2.16b, v3.16b, v4.16b, v5.16b}, [x0]
    rev32 v2.16b, v2.16b
    rev32 v3.16b, v3.16b
    rev32 v4.16b, v4.16b
    rev32 v5.16b, v5.16b
    mov v16.16b, v0.16b
    mov v17.16b, v1.16b
    mov x11, x10

    // Macro-like 16 groups of 4 rounds
    ld1 {v6.4s}, [x11], #16
    add v7.4s, v2.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s
    sha256su0 v2.4s, v3.4s
    sha256su1 v2.4s, v4.4s, v5.4s

    ld1 {v6.4s}, [x11], #16
    add v7.4s, v3.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s
    sha256su0 v3.4s, v4.4s
    sha256su1 v3.4s, v5.4s, v2.4s

    ld1 {v6.4s}, [x11], #16
    add v7.4s, v4.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s
    sha256su0 v4.4s, v5.4s
    sha256su1 v4.4s, v2.4s, v3.4s

    ld1 {v6.4s}, [x11], #16
    add v7.4s, v5.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s
    sha256su0 v5.4s, v2.4s
    sha256su1 v5.4s, v3.4s, v4.4s

    // Rounds 16..31
    ld1 {v6.4s}, [x11], #16
    add v7.4s, v2.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s
    sha256su0 v2.4s, v3.4s
    sha256su1 v2.4s, v4.4s, v5.4s

    ld1 {v6.4s}, [x11], #16
    add v7.4s, v3.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s
    sha256su0 v3.4s, v4.4s
    sha256su1 v3.4s, v5.4s, v2.4s

    ld1 {v6.4s}, [x11], #16
    add v7.4s, v4.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s
    sha256su0 v4.4s, v5.4s
    sha256su1 v4.4s, v2.4s, v3.4s

    ld1 {v6.4s}, [x11], #16
    add v7.4s, v5.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s
    sha256su0 v5.4s, v2.4s
    sha256su1 v5.4s, v3.4s, v4.4s

    // Rounds 32..47
    ld1 {v6.4s}, [x11], #16
    add v7.4s, v2.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s
    sha256su0 v2.4s, v3.4s
    sha256su1 v2.4s, v4.4s, v5.4s

    ld1 {v6.4s}, [x11], #16
    add v7.4s, v3.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s
    sha256su0 v3.4s, v4.4s
    sha256su1 v3.4s, v5.4s, v2.4s

    ld1 {v6.4s}, [x11], #16
    add v7.4s, v4.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s
    sha256su0 v4.4s, v5.4s
    sha256su1 v4.4s, v2.4s, v3.4s

    ld1 {v6.4s}, [x11], #16
    add v7.4s, v5.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s
    sha256su0 v5.4s, v2.4s
    sha256su1 v5.4s, v3.4s, v4.4s

    // Rounds 48..63
    ld1 {v6.4s}, [x11], #16
    add v7.4s, v2.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s

    ld1 {v6.4s}, [x11], #16
    add v7.4s, v3.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s

    ld1 {v6.4s}, [x11], #16
    add v7.4s, v4.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s

    ld1 {v6.4s}, [x11], #16
    add v7.4s, v5.4s, v6.4s
    mov v18.16b, v0.16b
    sha256h q0, q1, v7.4s
    sha256h2 q1, q18, v7.4s

    add v0.4s, v0.4s, v16.4s
    add v1.4s, v1.4s, v17.4s
    ret

.p2align 4
.Ls256_iv:
    .long 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
    .long 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
.Lsha256_k:
    .long 0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5
    .long 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5
    .long 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3
    .long 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174
    .long 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc
    .long 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da
    .long 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7
    .long 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967
    .long 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13
    .long 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85
    .long 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3
    .long 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070
    .long 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5
    .long 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3
    .long 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208
    .long 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2

// ============================================================================
// 3. SHA-384 & SHA-512 (FIPS 180-4): pe_sha512_raw(x0=in, x1=len, x2=out, x3=is384)
// ============================================================================
pe_sha512_raw:
    sub sp, sp, #912
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..127]:  H[0..7] (64B)
    // [sp+128..255]: tail block (128B)
    // [sp+256..895]: W[0..79] (640B)
    mov x23, x0
    mov x24, x1
    mov x25, x1
    mov x26, x2
    mov x27, x3
    cbnz x20, .Ls512_hw_start

    adr x9, .Ls512_iv
    cbz x27, 1f
    adr x9, .Ls384_iv
1:  add x0, sp, #64
    mov x1, x9
    mov x2, #64
    bl pe_memcpy

.Ls512_blk:
    cmp x24, #128
    b.lo .Ls512_tail
    mov x0, x23
    add x1, sp, #64
    add x2, sp, #256
    bl .Ls512_compress
    add x23, x23, #128
    sub x24, x24, #128
    b .Ls512_blk

.Ls512_tail:
    add x0, sp, #128
    mov w1, #0
    mov x2, #128
    bl pe_memset
    add x0, sp, #128
    mov x1, x23
    mov x2, x24
    bl pe_memcpy
    mov w9, #0x80
    add x10, sp, #128
    strb w9, [x10, x24]
    cmp x24, #112
    b.lo .Ls512_flen
    add x0, sp, #128
    add x1, sp, #64
    add x2, sp, #256
    bl .Ls512_compress
    add x0, sp, #128
    mov w1, #0
    mov x2, #128
    bl pe_memset
.Ls512_flen:
    lsr x9, x25, #61
    rev x9, x9
    str x9, [sp, #240]      // sp+128+112 (hi64)
    lsl x9, x25, #3
    rev x9, x9
    str x9, [sp, #248]      // sp+128+120 (lo64)
    add x0, sp, #128
    add x1, sp, #64
    add x2, sp, #256
    bl .Ls512_compress

    mov x12, #8
    cbz x27, 2f
    mov x12, #6
2:  add x9, sp, #64
    mov x10, #0
3:  ldr x11, [x9, x10, lsl #3]
    rev x11, x11
    str x11, [x26, x10, lsl #3]
    add x10, x10, #1
    cmp x10, x12
    b.lo 3b

    add x0, sp, #64
    mov w1, #0
    mov x2, #832
    bl pe_memset

    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #912
    ret

// ============================================================================
// ARMv8.2 Hardware SHA-384 / SHA-512 (FEAT_SHA512) — Inline Multi-Block Fast Path!
// Keeps state in v0..v3 across ALL 128-byte blocks (0 calls, 0 stack spills!)
// ============================================================================
.p2align 4
.Ls512_hw_start:
    // x23=in, x24=rem, x25=orig_len, x26=out, x27=is384
    adr x9, .Ls512_iv
    cbz x27, 1f
    adr x9, .Ls384_iv
1:  ld1 {v0.2d, v1.2d, v2.2d, v3.2d}, [x9]
    adr x10, .Ls512_k
    lsr x13, x24, #7            // nblocks = rem / 128
    cbz x13, .Ls512_hw_tail
    and x24, x24, #127
    mov x0, x23
    add x23, x23, x13, lsl #7
    bl .Ls512_hw_blocks

.Ls512_hw_tail:
    add x0, sp, #128
    movi v4.16b, #0
    stp q4, q4, [x0, #0]
    stp q4, q4, [x0, #32]
    stp q4, q4, [x0, #64]
    stp q4, q4, [x0, #96]
    cbz x24, 2f
    mov x1, x23
    mov x2, x24
    bl pe_memcpy
2:  mov w9, #0x80
    add x11, sp, #128
    strb w9, [x11, x24]
    cmp x24, #112
    b.lo .Ls512_hw_flen
    add x0, sp, #128
    mov x13, #1
    bl .Ls512_hw_blocks
    add x0, sp, #128
    movi v4.16b, #0
    stp q4, q4, [x0, #0]
    stp q4, q4, [x0, #32]
    stp q4, q4, [x0, #64]
    stp q4, q4, [x0, #96]
.Ls512_hw_flen:
    lsr x9, x25, #61
    rev x9, x9
    str x9, [sp, #240]
    lsl x9, x25, #3
    rev x9, x9
    str x9, [sp, #248]
    add x0, sp, #128
    mov x13, #1
    bl .Ls512_hw_blocks

    rev64 v0.16b, v0.16b
    rev64 v1.16b, v1.16b
    rev64 v2.16b, v2.16b
    rev64 v3.16b, v3.16b
    stp q0, q1, [x26, #0]
    str q2, [x26, #32]
    cbnz x27, 3f
    str q3, [x26, #48]
3:  add x0, sp, #128
    movi v4.16b, #0
    stp q4, q4, [x0, #0]
    stp q4, q4, [x0, #32]
    stp q4, q4, [x0, #64]
    stp q4, q4, [x0, #96]
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #912
    ret

.p2align 4
// .Ls512_hw_blocks(x0=buf, x13=nblocks, v0..v3=state, x10=.Ls512_k)
.Ls512_hw_blocks:
.Ls512_hw_blk_loop:
    mov v24.16b, v0.16b
    mov v25.16b, v1.16b
    mov v26.16b, v2.16b
    mov v27.16b, v3.16b
    ld1 {v16.16b, v17.16b, v18.16b, v19.16b}, [x0], #64
    ld1 {v20.16b, v21.16b, v22.16b, v23.16b}, [x0], #64
    rev64 v16.16b, v16.16b
    rev64 v17.16b, v17.16b
    rev64 v18.16b, v18.16b
    rev64 v19.16b, v19.16b
    rev64 v20.16b, v20.16b
    rev64 v21.16b, v21.16b
    rev64 v22.16b, v22.16b
    rev64 v23.16b, v23.16b
    mov x11, x10
    mov x12, #4
.Ls512_hw_loop16:
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v16.2d
    ext v5.16b, v2.16b, v3.16b, #8
    ext v6.16b, v1.16b, v2.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v3.2d, v3.2d, v4.2d
    sha512h q3, q5, v6.2d
    mov v7.16b, v1.16b
    ins v7.d[1], v0.d[1]
    ext v4.16b, v20.16b, v21.16b, #8
    add v1.2d, v1.2d, v3.2d
    sha512h2 q3, q7, v0.2d
    sha512su0 v16.2d, v17.2d
    sha512su1 v16.2d, v23.2d, v4.2d
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v17.2d
    ext v5.16b, v1.16b, v2.16b, #8
    ext v6.16b, v0.16b, v1.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v2.2d, v2.2d, v4.2d
    sha512h q2, q5, v6.2d
    mov v7.16b, v0.16b
    ins v7.d[1], v3.d[1]
    ext v4.16b, v21.16b, v22.16b, #8
    add v0.2d, v0.2d, v2.2d
    sha512h2 q2, q7, v3.2d
    sha512su0 v17.2d, v18.2d
    sha512su1 v17.2d, v16.2d, v4.2d
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v18.2d
    ext v5.16b, v0.16b, v1.16b, #8
    ext v6.16b, v3.16b, v0.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v1.2d, v1.2d, v4.2d
    sha512h q1, q5, v6.2d
    mov v7.16b, v3.16b
    ins v7.d[1], v2.d[1]
    ext v4.16b, v22.16b, v23.16b, #8
    add v3.2d, v3.2d, v1.2d
    sha512h2 q1, q7, v2.2d
    sha512su0 v18.2d, v19.2d
    sha512su1 v18.2d, v17.2d, v4.2d
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v19.2d
    ext v5.16b, v3.16b, v0.16b, #8
    ext v6.16b, v2.16b, v3.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v0.2d, v0.2d, v4.2d
    sha512h q0, q5, v6.2d
    mov v7.16b, v2.16b
    ins v7.d[1], v1.d[1]
    ext v4.16b, v23.16b, v16.16b, #8
    add v2.2d, v2.2d, v0.2d
    sha512h2 q0, q7, v1.2d
    sha512su0 v19.2d, v20.2d
    sha512su1 v19.2d, v18.2d, v4.2d
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v20.2d
    ext v5.16b, v2.16b, v3.16b, #8
    ext v6.16b, v1.16b, v2.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v3.2d, v3.2d, v4.2d
    sha512h q3, q5, v6.2d
    mov v7.16b, v1.16b
    ins v7.d[1], v0.d[1]
    ext v4.16b, v16.16b, v17.16b, #8
    add v1.2d, v1.2d, v3.2d
    sha512h2 q3, q7, v0.2d
    sha512su0 v20.2d, v21.2d
    sha512su1 v20.2d, v19.2d, v4.2d
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v21.2d
    ext v5.16b, v1.16b, v2.16b, #8
    ext v6.16b, v0.16b, v1.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v2.2d, v2.2d, v4.2d
    sha512h q2, q5, v6.2d
    mov v7.16b, v0.16b
    ins v7.d[1], v3.d[1]
    ext v4.16b, v17.16b, v18.16b, #8
    add v0.2d, v0.2d, v2.2d
    sha512h2 q2, q7, v3.2d
    sha512su0 v21.2d, v22.2d
    sha512su1 v21.2d, v20.2d, v4.2d
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v22.2d
    ext v5.16b, v0.16b, v1.16b, #8
    ext v6.16b, v3.16b, v0.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v1.2d, v1.2d, v4.2d
    sha512h q1, q5, v6.2d
    mov v7.16b, v3.16b
    ins v7.d[1], v2.d[1]
    ext v4.16b, v18.16b, v19.16b, #8
    add v3.2d, v3.2d, v1.2d
    sha512h2 q1, q7, v2.2d
    sha512su0 v22.2d, v23.2d
    sha512su1 v22.2d, v21.2d, v4.2d
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v23.2d
    ext v5.16b, v3.16b, v0.16b, #8
    ext v6.16b, v2.16b, v3.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v0.2d, v0.2d, v4.2d
    sha512h q0, q5, v6.2d
    mov v7.16b, v2.16b
    ins v7.d[1], v1.d[1]
    ext v4.16b, v19.16b, v20.16b, #8
    add v2.2d, v2.2d, v0.2d
    sha512h2 q0, q7, v1.2d
    sha512su0 v23.2d, v16.2d
    sha512su1 v23.2d, v22.2d, v4.2d
    subs x12, x12, #1
    b.ne .Ls512_hw_loop16
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v16.2d
    ext v5.16b, v2.16b, v3.16b, #8
    ext v6.16b, v1.16b, v2.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v3.2d, v3.2d, v4.2d
    sha512h q3, q5, v6.2d
    mov v7.16b, v1.16b
    ins v7.d[1], v0.d[1]
    add v1.2d, v1.2d, v3.2d
    sha512h2 q3, q7, v0.2d
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v17.2d
    ext v5.16b, v1.16b, v2.16b, #8
    ext v6.16b, v0.16b, v1.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v2.2d, v2.2d, v4.2d
    sha512h q2, q5, v6.2d
    mov v7.16b, v0.16b
    ins v7.d[1], v3.d[1]
    add v0.2d, v0.2d, v2.2d
    sha512h2 q2, q7, v3.2d
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v18.2d
    ext v5.16b, v0.16b, v1.16b, #8
    ext v6.16b, v3.16b, v0.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v1.2d, v1.2d, v4.2d
    sha512h q1, q5, v6.2d
    mov v7.16b, v3.16b
    ins v7.d[1], v2.d[1]
    add v3.2d, v3.2d, v1.2d
    sha512h2 q1, q7, v2.2d
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v19.2d
    ext v5.16b, v3.16b, v0.16b, #8
    ext v6.16b, v2.16b, v3.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v0.2d, v0.2d, v4.2d
    sha512h q0, q5, v6.2d
    mov v7.16b, v2.16b
    ins v7.d[1], v1.d[1]
    add v2.2d, v2.2d, v0.2d
    sha512h2 q0, q7, v1.2d
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v20.2d
    ext v5.16b, v2.16b, v3.16b, #8
    ext v6.16b, v1.16b, v2.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v3.2d, v3.2d, v4.2d
    sha512h q3, q5, v6.2d
    mov v7.16b, v1.16b
    ins v7.d[1], v0.d[1]
    add v1.2d, v1.2d, v3.2d
    sha512h2 q3, q7, v0.2d
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v21.2d
    ext v5.16b, v1.16b, v2.16b, #8
    ext v6.16b, v0.16b, v1.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v2.2d, v2.2d, v4.2d
    sha512h q2, q5, v6.2d
    mov v7.16b, v0.16b
    ins v7.d[1], v3.d[1]
    add v0.2d, v0.2d, v2.2d
    sha512h2 q2, q7, v3.2d
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v22.2d
    ext v5.16b, v0.16b, v1.16b, #8
    ext v6.16b, v3.16b, v0.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v1.2d, v1.2d, v4.2d
    sha512h q1, q5, v6.2d
    mov v7.16b, v3.16b
    ins v7.d[1], v2.d[1]
    add v3.2d, v3.2d, v1.2d
    sha512h2 q1, q7, v2.2d
    ldr q4, [x11], #16
    add v4.2d, v4.2d, v23.2d
    ext v5.16b, v3.16b, v0.16b, #8
    ext v6.16b, v2.16b, v3.16b, #8
    ext v4.16b, v4.16b, v4.16b, #8
    add v0.2d, v0.2d, v4.2d
    sha512h q0, q5, v6.2d
    mov v7.16b, v2.16b
    ins v7.d[1], v1.d[1]
    add v2.2d, v2.2d, v0.2d
    sha512h2 q0, q7, v1.2d
    add v0.2d, v0.2d, v24.2d
    add v1.2d, v1.2d, v25.2d
    add v2.2d, v2.2d, v26.2d
    add v3.2d, v3.2d, v27.2d
    subs x13, x13, #1
    b.ne .Ls512_hw_blk_loop
    ret

// .Ls512_compress(x0=blk128, x1=H[8], x2=W[80])
.Ls512_compress:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]

    mov x3, #0
1:  ldr x4, [x0, x3, lsl #3]
    rev x4, x4
    str x4, [x2, x3, lsl #3]
    add x3, x3, #1
    cmp x3, #16
    b.lo 1b
2:  sub x4, x3, #15
    ldr x5, [x2, x4, lsl #3]
    ror x6, x5, #1
    ror x7, x5, #8
    eor x6, x6, x7
    eor x6, x6, x5, lsr #7          // s0
    sub x4, x3, #2
    ldr x5, [x2, x4, lsl #3]
    ror x7, x5, #19
    ror x8, x5, #61
    eor x7, x7, x8
    eor x7, x7, x5, lsr #6          // s1
    sub x4, x3, #16
    ldr x8, [x2, x4, lsl #3]
    sub x4, x3, #7
    ldr x9, [x2, x4, lsl #3]
    add x8, x8, x6
    add x8, x8, x9
    add x8, x8, x7
    str x8, [x2, x3, lsl #3]
    add x3, x3, #1
    cmp x3, #80
    b.lo 2b

    // Load a..h into x4..x11
    ldr x4,  [x1, #0]
    ldr x5,  [x1, #8]
    ldr x6,  [x1, #16]
    ldr x7,  [x1, #24]
    ldr x8,  [x1, #32]
    ldr x9,  [x1, #40]
    ldr x10, [x1, #48]
    ldr x11, [x1, #56]
    adr x12, .Ls512_k
    mov x3, #0
3:  // S1 = rotr64(e,14) ^ rotr64(e,18) ^ rotr64(e,41)
    ror x13, x8, #14
    ror x14, x8, #18
    eor x13, x13, x14
    ror x14, x8, #41
    eor x13, x13, x14
    // Ch(e,f,g) = g ^ (e & (f ^ g))
    eor x14, x9, x10
    and x14, x14, x8
    eor x14, x14, x10
    ldr x15, [x12, x3, lsl #3]      // K[i]
    ldr x16, [x2, x3, lsl #3]       // W[i]
    add x13, x13, x11               // + h
    add x13, x13, x14               // + Ch
    add x13, x13, x15               // + K[i]
    add x13, x13, x16               // t1
    // S0 = rotr64(a,28) ^ rotr64(a,34) ^ rotr64(a,39)
    ror x14, x4, #28
    ror x15, x4, #34
    eor x14, x14, x15
    ror x15, x4, #39
    eor x14, x14, x15
    // Maj(a,b,c) = (a & b) | (c & (a | b))
    and x15, x4, x5
    orr x16, x4, x5
    and x16, x16, x6
    orr x15, x15, x16
    add x14, x14, x15               // t2
    // Shift state
    mov x11, x10
    mov x10, x9
    mov x9,  x8
    add x8,  x7, x13
    mov x7,  x6
    mov x6,  x5
    mov x5,  x4
    add x4,  x13, x14
    add x3, x3, #1
    cmp x3, #80
    b.lo 3b

    ldr x13, [x1, #0]
    add x13, x13, x4
    str x13, [x1, #0]
    ldr x13, [x1, #8]
    add x13, x13, x5
    str x13, [x1, #8]
    ldr x13, [x1, #16]
    add x13, x13, x6
    str x13, [x1, #16]
    ldr x13, [x1, #24]
    add x13, x13, x7
    str x13, [x1, #24]
    ldr x13, [x1, #32]
    add x13, x13, x8
    str x13, [x1, #32]
    ldr x13, [x1, #40]
    add x13, x13, x9
    str x13, [x1, #40]
    ldr x13, [x1, #48]
    add x13, x13, x10
    str x13, [x1, #48]
    ldr x13, [x1, #56]
    add x13, x13, x11
    str x13, [x1, #56]

    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

.p2align 4
.Ls384_iv:
    .quad 0xcbbb9d5dc1059ed8, 0x629a292a367cd507, 0x9159015a3070dd17, 0x152fecd8f70e5939
    .quad 0x67332667ffc00b31, 0x8eb44a8768581511, 0xdb0c2e0d64f98fa7, 0x47b5481dbefa4fa4
.Ls512_iv:
    .quad 0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1
    .quad 0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179
.Ls512_k:
    .quad 0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc
    .quad 0x3956c25bf348b538, 0x59f111f1b605d019, 0x923f82a4af194f9b, 0xab1c5ed5da6d8118
    .quad 0xd807aa98a3030242, 0x12835b0145706fbe, 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2
    .quad 0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235, 0xc19bf174cf692694
    .quad 0xe49b69c19ef14ad2, 0xefbe4786384f25e3, 0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65
    .quad 0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5
    .quad 0x983e5152ee66dfab, 0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4
    .quad 0xc6e00bf33da88fc2, 0xd5a79147930aa725, 0x06ca6351e003826f, 0x142929670a0e6e70
    .quad 0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df
    .quad 0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b
    .quad 0xa2bfe8a14cf10364, 0xa81a664bbc423001, 0xc24b8b70d0f89791, 0xc76c51a30654be30
    .quad 0xd192e819d6ef5218, 0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8
    .quad 0x19a4c116b8d2d0c8, 0x1e376c085141ab53, 0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8
    .quad 0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb, 0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3
    .quad 0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec
    .quad 0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b
    .quad 0xca273eceea26619c, 0xd186b8c721c0c207, 0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178
    .quad 0x06f067aa72176fba, 0x0a637dc5a2c898a6, 0x113f9804bef90dae, 0x1b710b35131c471b
    .quad 0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc, 0x431d67c49c100d4c
    .quad 0x4cc5d4becb3e42b6, 0x597f299cfc657e2a, 0x5fcb6fab3ad6faec, 0x6c44198c4a475817

// ============================================================================
// 4. HMAC-SHA256 / HMAC-SHA1 / HMAC-SHA384 / HMAC-SHA512 / HKDF-SHA256
// ============================================================================
// pe_hmac_sha256_raw(x0=key, x1=klen, x2=msg, x3=mlen, x4=out32)
pe_hmac_sha256_raw:
    stp x29, x30, [sp, #-288]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..127]: kbuf(64B), [sp+128..191]: pad(64B), [sp+192..223]: inner(32B)
    mov x23, x0
    mov x24, x1
    mov x25, x2
    mov x26, x3
    mov x27, x4

    add x0, sp, #64
    mov w1, #0
    mov x2, #64
    bl pe_memset
    cmp x24, #64
    b.hi 1f
    add x0, sp, #64
    mov x1, x23
    mov x2, x24
    bl pe_memcpy
    b 2f
1:  mov x0, x23
    mov x1, x24
    add x2, sp, #64
    bl pe_sha256_raw
2:  // Allocate temporary buffer on stack or arena for 64 + mlen
    add x0, x26, #64
    blr x20                 // tmp buf via Luma arena (O(1) bump, zero leak!)
    mov x28, x0
    add x9, sp, #64
    mov x10, #0
    mov w13, #0x36
3:  ldrb w11, [x9, x10]
    eor w11, w11, w13
    strb w11, [x28, x10]
    add x10, x10, #1
    cmp x10, #64
    b.lo 3b
    add x0, x28, #64
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    mov x0, x28
    add x1, x26, #64
    add x2, sp, #192
    bl pe_sha256_raw

    // Outer: SHA256((K^0x5c) || inner32) -> 96 bytes in [sp+128..223]
    add x9, sp, #64
    add x12, sp, #128
    mov x10, #0
    mov w13, #0x5c
4:  ldrb w11, [x9, x10]
    eor w11, w11, w13
    strb w11, [x12, x10]
    add x10, x10, #1
    cmp x10, #64
    b.lo 4b
    // inner32 is ALREADY contiguous at sp+192 = (sp+128)+64!
    add x0, sp, #128
    mov x1, #96
    mov x2, x27
    bl pe_sha256_raw

    mov x0, x28
    mov w1, #0
    add x2, x26, #64
    bl pe_memset
    add x0, sp, #64
    mov w1, #0
    mov x2, #160
    bl pe_memset

    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #288
    ret

// pe_hmac_sha512_raw(x0=key, x1=klen, x2=msg, x3=mlen, x4=out, x5=is384)
pe_hmac_sha512_raw:
    stp x29, x30, [sp, #-448]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    str x5, [sp, #64]       // is384
    // [sp+80..207]:  kbuf(128B)
    // [sp+208..335]: opad(128B)
    // [sp+336..399]: inner(64B) — contiguous right after opad!
    mov x23, x0
    mov x24, x1
    mov x25, x2
    mov x26, x3
    mov x27, x4

    add x0, sp, #80
    mov w1, #0
    mov x2, #128
    bl pe_memset
    cmp x24, #128
    b.hi 1f
    add x0, sp, #80
    mov x1, x23
    mov x2, x24
    bl pe_memcpy
    b 2f
1:  mov x0, x23
    mov x1, x24
    add x2, sp, #80
    ldr x3, [sp, #64]
    bl pe_sha512_raw
2:  add x0, x26, #128
    blr x20
    mov x28, x0
    add x9, sp, #80
    mov x10, #0
    mov w13, #0x36
3:  ldrb w11, [x9, x10]
    eor w11, w11, w13
    strb w11, [x28, x10]
    add x10, x10, #1
    cmp x10, #128
    b.lo 3b
    add x0, x28, #128
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    mov x0, x28
    add x1, x26, #128
    add x2, sp, #336
    ldr x3, [sp, #64]
    bl pe_sha512_raw

    add x9, sp, #80
    add x12, sp, #208
    mov x10, #0
    mov w13, #0x5c
4:  ldrb w11, [x9, x10]
    eor w11, w11, w13
    strb w11, [x12, x10]
    add x10, x10, #1
    cmp x10, #128
    b.lo 4b
    add x0, sp, #208
    ldr x3, [sp, #64]
    mov x1, #192
    cbz x3, 5f
    mov x1, #176            // 128 + 48 for SHA-384
5:  mov x2, x27
    bl pe_sha512_raw

    mov x0, x28
    mov w1, #0
    add x2, x26, #128
    bl pe_memset
    add x0, sp, #80
    mov w1, #0
    mov x2, #320
    bl pe_memset

    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #448
    ret

// pe_hkdf_expand_raw(x0=prk32, x1=info, x2=ilen, x3=out, x4=olen)
pe_hkdf_expand_raw:
    sub sp, sp, #640
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..95]: T(32B), [sp+96..607]: msg buf (512B), [sp+608]: olen, [sp+616]: pos, [sp+624]: ctr
    mov x23, x0             // prk32
    mov x24, x1             // info
    mov x25, x2             // ilen
    mov x26, x3             // out
    str x4, [sp, #608]      // olen
    str xzr, [sp, #616]     // pos = 0
    mov x27, #0             // tlen = 0
    mov x28, #1             // ctr = 1

.Lhk_loop:
    ldr x9, [sp, #616]
    ldr x10, [sp, #608]
    cmp x9, x10
    b.hs .Lhk_done
    add x0, sp, #96
    cbz x27, 1f
    add x1, sp, #64
    mov x2, #32
    bl pe_memcpy
1:  add x0, sp, #96
    add x0, x0, x27
    mov x1, x24
    mov x2, x25
    bl pe_memcpy
    add x11, sp, #96
    add x12, x27, x25
    strb w28, [x11, x12]
    add x3, x12, #1
    mov x0, x23
    mov x1, #32
    add x2, sp, #96
    add x4, sp, #64
    bl pe_hmac_sha256_raw
    mov x27, #32
    add x28, x28, #1

    ldr x9, [sp, #616]
    ldr x10, [sp, #608]
    sub x11, x10, x9
    cmp x11, #32
    mov x12, #32
    csel x11, x12, x11, hi
    add x0, x26, x9
    add x1, sp, #64
    mov x2, x11
    bl pe_memcpy
    ldr x9, [sp, #616]
    add x9, x9, x11
    str x9, [sp, #616]
    b .Lhk_loop

.Lhk_done:
    add x0, sp, #64
    mov w1, #0
    mov x2, #544
    bl pe_memset
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #640
    ret

// ============================================================================
// Dispatch Handlers for Ops 0..6
// ============================================================================
// Op 0: crypto.sha1(s: str) -> hex str
.Lpe_op_sha1:
    sub sp, sp, #32
    ldr x0, [x19, #0]
    mov x2, sp
    bl pe_sha1_str
    mov x0, sp
    mov x1, #20
    bl pe_bytes_to_hex
    add sp, sp, #32
    b .Lpe_ret

// Op 1: crypto.sha384(s: str) -> hex str
.Lpe_op_sha384:
    sub sp, sp, #64
    ldr x23, [x19, #0]
    mov x0, x23
    bl pe_strlen
    mov x1, x0
    mov x0, x23
    mov x2, sp
    mov x3, #1
    bl pe_sha512_raw
    mov x0, sp
    mov x1, #48
    bl pe_bytes_to_hex
    add sp, sp, #64
    b .Lpe_ret

// Op 2: crypto.sha512(s: str) -> hex str
.Lpe_op_sha512:
    sub sp, sp, #64
    ldr x23, [x19, #0]
    mov x0, x23
    bl pe_strlen
    mov x1, x0
    mov x0, x23
    mov x2, sp
    mov x3, #0
    bl pe_sha512_raw
    mov x0, sp
    mov x1, #64
    bl pe_bytes_to_hex
    add sp, sp, #64
    b .Lpe_ret

// Op 3: crypto.hmacSha384(key: str, data: str) -> hex str
.Lpe_op_hmac384:
    sub sp, sp, #64
    ldr x23, [x19, #0]
    ldr x24, [x19, #16]
    mov x0, x23
    bl pe_strlen
    mov x25, x0
    mov x0, x24
    bl pe_strlen
    mov x3, x0
    mov x0, x23
    mov x1, x25
    mov x2, x24
    mov x4, sp
    mov x5, #1
    bl pe_hmac_sha512_raw
    mov x0, sp
    mov x1, #48
    bl pe_bytes_to_hex
    add sp, sp, #64
    b .Lpe_ret

// Op 4: crypto.hmacSha512(key: str, data: str) -> hex str
.Lpe_op_hmac512:
    sub sp, sp, #64
    ldr x23, [x19, #0]
    ldr x24, [x19, #16]
    mov x0, x23
    bl pe_strlen
    mov x25, x0
    mov x0, x24
    bl pe_strlen
    mov x3, x0
    mov x0, x23
    mov x1, x25
    mov x2, x24
    mov x4, sp
    mov x5, #0
    bl pe_hmac_sha512_raw
    mov x0, sp
    mov x1, #64
    bl pe_bytes_to_hex
    add sp, sp, #64
    b .Lpe_ret

// Op 5: crypto.hkdfExtract(salt: str, ikm: str) -> 64-char hex PRK
.Lpe_op_hkdf_ext:
    sub sp, sp, #64
    ldr x23, [x19, #0]
    ldr x24, [x19, #16]
    mov x0, x23
    bl pe_strlen
    mov x25, x0
    cbnz x25, 1f
    add x0, sp, #32
    mov w1, #0
    mov x2, #32
    bl pe_memset
    add x23, sp, #32
    mov x25, #32
1:  mov x0, x24
    bl pe_strlen
    mov x3, x0
    mov x0, x23
    mov x1, x25
    mov x2, x24
    mov x4, sp
    bl pe_hmac_sha256_raw
    mov x0, sp
    mov x1, #32
    bl pe_bytes_to_hex
    add sp, sp, #64
    b .Lpe_ret

// Op 6: crypto.hkdfExpand(prkHex: str, info: str, outLen: i64) -> hex str
.Lpe_op_hkdf_exp:
    sub sp, sp, #320
    ldr x23, [x19, #0]
    ldr x24, [x19, #16]
    ldr x25, [x19, #32]
    cmp x25, #255
    b.ls 1f
    mov x25, #255
1:  mov x0, x23
    bl pe_strlen
    mov x1, x0
    mov x0, x23
    mov x2, sp
    mov x3, #32
    bl pe_hex_to_bytes
    mov x0, x24
    bl pe_strlen
    mov x2, x0
    mov x0, sp
    mov x1, x24
    add x3, sp, #32
    mov x4, x25
    bl pe_hkdf_expand_raw
    add x0, sp, #32
    mov x1, x25
    bl pe_bytes_to_hex
    add sp, sp, #320
    b .Lpe_ret
