// compiler/backend/arm64/prod_ext/tls_kdf.s
// 100% Pure ARM64 Assembly: MD5, HMAC-SHA1, HMAC-MD5, RFC 8446 HKDF-Expand-Label,
// RFC 5246 TLS 1.2 PRF, RFC 2246 TLS 1.0/1.1 PRF, RFC 6101 SSL 3.0 PRF,
// Ed25519 raw pub/sign helpers, PEM decoder, and RFC 5280 Ed25519 self-signed X.509 builder.

// ============================================================================
// 1. RFC 1321 MD5: pe_md5_raw(x0=in, x1=len, x2=out16)
// ============================================================================
pe_md5_raw:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    // [sp+48..63]: H[4] (a,b,c,d), [sp+64..127]: tail block (64B)
    mov x23, x0
    mov x24, x1
    mov x25, x1
    mov x26, x2

    adr x9, .Lmd5_iv
    ldp x10, x11, [x9]
    stp x10, x11, [sp, #48]

.Lmd5_blk:
    cmp x24, #64
    b.lo .Lmd5_tail
    mov x0, x23
    add x1, sp, #48
    bl .Lmd5_compress
    add x23, x23, #64
    sub x24, x24, #64
    b .Lmd5_blk

.Lmd5_tail:
    add x0, sp, #64
    mov w1, #0
    mov x2, #64
    bl pe_memset
    add x0, sp, #64
    mov x1, x23
    mov x2, x24
    bl pe_memcpy
    mov w9, #0x80
    add x10, sp, #64
    strb w9, [x10, x24]
    cmp x24, #56
    b.lo .Lmd5_len
    add x0, sp, #64
    add x1, sp, #48
    bl .Lmd5_compress
    add x0, sp, #64
    mov w1, #0
    mov x2, #64
    bl pe_memset
.Lmd5_len:
    lsl x9, x25, #3
    str x9, [sp, #120]
    add x0, sp, #64
    add x1, sp, #48
    bl .Lmd5_compress

    ldp x10, x11, [sp, #48]
    stp x10, x11, [x26]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// .Lmd5_compress(x0=blk64, x1=H[4])
.Lmd5_compress:
    ldr w4, [x1, #0]
    ldr w5, [x1, #4]
    ldr w6, [x1, #8]
    ldr w7, [x1, #12]
    adr x14, .Lmd5_k
    adr x15, .Lmd5_s
    mov x3, #0
.Lmd5_rlp:
    cmp x3, #16
    b.hs 1f
    // F = (b & c) | (~b & d), g = i
    and w8, w5, w6
    bic w9, w7, w5
    orr w8, w8, w9
    mov x10, x3
    b 4f
1:  cmp x3, #32
    b.hs 2f
    // G = (d & b) | (~d & c), g = (5*i + 1) & 15
    and w8, w7, w5
    bic w9, w6, w7
    orr w8, w8, w9
    add x10, x3, x3, lsl #2
    add x10, x10, #1
    and x10, x10, #15
    b 4f
2:  cmp x3, #48
    b.hs 3f
    // H = b ^ c ^ d, g = (3*i + 5) & 15
    eor w8, w5, w6
    eor w8, w8, w7
    add x10, x3, x3, lsl #1
    add x10, x10, #5
    and x10, x10, #15
    b 4f
3:  // I = c ^ (b | ~d), g = (7*i) & 15
    mvn w9, w7
    orr w9, w5, w9
    eor w8, w6, w9
    lsl x10, x3, #3
    sub x10, x10, x3
    and x10, x10, #15
4:  ldr w9, [x0, x10, lsl #2]
    ldr w11, [x14, x3, lsl #2]
    add w8, w8, w4
    add w8, w8, w9
    add w8, w8, w11
    ldrb w12, [x15, x3]
    mov w13, #32
    sub w13, w13, w12
    ror w8, w8, w13
    add w8, w8, w5
    mov w4, w7
    mov w7, w6
    mov w6, w5
    mov w5, w8
    add x3, x3, #1
    cmp x3, #64
    b.lo .Lmd5_rlp

    ldr w8, [x1, #0]
    add w8, w8, w4
    str w8, [x1, #0]
    ldr w8, [x1, #4]
    add w8, w8, w5
    str w8, [x1, #4]
    ldr w8, [x1, #8]
    add w8, w8, w6
    str w8, [x1, #8]
    ldr w8, [x1, #12]
    add w8, w8, w7
    str w8, [x1, #12]
    ret

.p2align 2
.Lmd5_iv:
    .long 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476
.Lmd5_k:
    .long 0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee
    .long 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501
    .long 0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be
    .long 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821
    .long 0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa
    .long 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8
    .long 0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed
    .long 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a
    .long 0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c
    .long 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70
    .long 0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05
    .long 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665
    .long 0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039
    .long 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1
    .long 0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1
    .long 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391
.Lmd5_s:
    .byte 7,12,17,22, 7,12,17,22, 7,12,17,22, 7,12,17,22
    .byte 5, 9,14,20, 5, 9,14,20, 5, 9,14,20, 5, 9,14,20
    .byte 4,11,16,23, 4,11,16,23, 4,11,16,23, 4,11,16,23
    .byte 6,10,15,21, 6,10,15,21, 6,10,15,21, 6,10,15,21
.p2align 2

// ============================================================================
// 2. HMAC-SHA1 & HMAC-MD5
// ============================================================================
// pe_hmac_sha1_raw(x0=key, x1=klen, x2=data, x3=dlen, x4=out20)
pe_hmac_sha1_raw:
    stp x29, x30, [sp, #-272]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..127]: kblk64, [sp+128..191]: ipad64, [sp+192..255]: opad64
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
    b.ls 1f
    mov x0, x23
    mov x1, x24
    add x2, sp, #64
    bl pe_sha1_raw
    b 2f
1:  add x0, sp, #64
    mov x1, x23
    mov x2, x24
    bl pe_memcpy
2:  mov w14, #0x36
    mov w15, #0x5c
    mov x9, #0
3:  add x10, sp, #64
    ldrb w11, [x10, x9]
    eor w12, w11, w14
    eor w13, w11, w15
    add x10, sp, #128
    strb w12, [x10, x9]
    add x10, sp, #192
    strb w13, [x10, x9]
    add x9, x9, #1
    cmp x9, #64
    b.lo 3b

    add x0, x26, #64
    blr x20
    mov x28, x0
    mov x0, x28
    add x1, sp, #128
    mov x2, #64
    bl pe_memcpy
    add x0, x28, #64
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    mov x0, x28
    add x1, x26, #64
    add x2, sp, #64         // reuse kblk[0..19] for inner hash
    bl pe_sha1_raw

    // outer: opad64 || inner20 (84B -> put in x28 since x28 >= 64? Wait: dlen could be 0! Allocate 96B on stack or reuse!)
    sub sp, sp, #96
    mov x0, sp
    add x1, sp, #288        // 192 + 96
    mov x2, #64
    bl pe_memcpy
    add x0, sp, #64
    add x1, sp, #160        // 64 + 96
    mov x2, #20
    bl pe_memcpy
    mov x0, sp
    mov x1, #84
    mov x2, x27
    bl pe_sha1_raw
    add sp, sp, #96

    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #272
    ret

// pe_hmac_md5_raw(x0=key, x1=klen, x2=data, x3=dlen, x4=out16)
pe_hmac_md5_raw:
    stp x29, x30, [sp, #-272]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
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
    b.ls 1f
    mov x0, x23
    mov x1, x24
    add x2, sp, #64
    bl pe_md5_raw
    b 2f
1:  add x0, sp, #64
    mov x1, x23
    mov x2, x24
    bl pe_memcpy
2:  mov w14, #0x36
    mov w15, #0x5c
    mov x9, #0
3:  add x10, sp, #64
    ldrb w11, [x10, x9]
    eor w12, w11, w14
    eor w13, w11, w15
    add x10, sp, #128
    strb w12, [x10, x9]
    add x10, sp, #192
    strb w13, [x10, x9]
    add x9, x9, #1
    cmp x9, #64
    b.lo 3b

    add x0, x26, #64
    blr x20
    mov x28, x0
    mov x0, x28
    add x1, sp, #128
    mov x2, #64
    bl pe_memcpy
    add x0, x28, #64
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    mov x0, x28
    add x1, x26, #64
    add x2, sp, #64
    bl pe_md5_raw

    sub sp, sp, #96
    mov x0, sp
    add x1, sp, #288
    mov x2, #64
    bl pe_memcpy
    add x0, sp, #64
    add x1, sp, #160
    mov x2, #16
    bl pe_memcpy
    mov x0, sp
    mov x1, #80
    mov x2, x27
    bl pe_md5_raw
    add sp, sp, #96

    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #272
    ret

// ============================================================================
// 3. RFC 8446 HKDF-Expand-Label (TLS 1.3 / DTLS 1.3)
//    pe_hkdf_expand_label(x0=secret32, x1=label_cstr, x2=ctx, x3=ctx_len, x4=out, x5=out_len)
// ============================================================================
pe_hkdf_expand_label:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x23, x0             // secret
    mov x24, x1             // label_cstr
    mov x25, x2             // ctx
    mov x26, x3             // ctx_len
    mov x27, x4             // out
    mov x28, x5             // out_len

    mov x0, x24
    bl pe_strlen
    mov x9, x0              // label_len
    // Build HkdfLabel at [sp+64..]
    add x10, sp, #64
    lsr w11, w28, #8
    strb w11, [x10, #0]
    strb w28, [x10, #1]
    add w11, w9, #6
    strb w11, [x10, #2]
    mov w11, #'t'
    strb w11, [x10, #3]
    mov w11, #'l'
    strb w11, [x10, #4]
    mov w11, #'s'
    strb w11, [x10, #5]
    mov w11, #'1'
    strb w11, [x10, #6]
    mov w11, #'3'
    strb w11, [x10, #7]
    mov w11, #' '
    strb w11, [x10, #8]
    str x9, [sp, #208]
    add x0, x10, #9
    mov x1, x24
    mov x2, x9
    bl pe_memcpy
    ldr x9, [sp, #208]
    add x10, sp, #64
    add x11, x9, #9
    strb w26, [x10, x11]
    add x11, x11, #1
    str x11, [sp, #208]
    cbz x26, 1f
    add x0, x10, x11
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
1:  ldr x11, [sp, #208]
    add x2, x11, x26        // total info len
    mov x0, x23
    add x1, sp, #64
    mov x3, x27
    mov x4, x28
    bl pe_hkdf_expand_raw

    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #224
    ret

// ============================================================================
// 4. RFC 5246 TLS 1.2 PRF (P_SHA256)
//    pe_tls12_prf(x0=secret, x1=slen, x2=label_cstr, x3=seed, x4=seed_len, x5=out, x6=out_len)
// ============================================================================
pe_tls12_prf:
    stp x29, x30, [sp, #-448]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..95]: A(i) (32B), [sp+96..127]: blk (32B), [sp+128..383]: A||full_seed (256B)
    // [sp+384]: secret, [sp+392]: slen, [sp+400]: out, [sp+408]: out_len, [sp+416]: full_seed_len
    str x0, [sp, #384]
    str x1, [sp, #392]
    str x5, [sp, #400]
    str x6, [sp, #408]
    mov x23, x2             // label
    mov x24, x3             // seed
    mov x25, x4             // seed_len

    mov x0, x23
    bl pe_strlen
    mov x26, x0             // label_len
    // full_seed at [sp+160..] (right after 32B A(i) slot at [sp+128..159]!)
    add x0, sp, #160
    mov x1, x23
    mov x2, x26
    bl pe_memcpy
    add x0, sp, #160
    add x0, x0, x26
    mov x1, x24
    mov x2, x25
    bl pe_memcpy
    add x26, x26, x25
    str x26, [sp, #416]     // full_seed_len

    // A(1) = HMAC-SHA256(secret, full_seed)
    ldr x0, [sp, #384]
    ldr x1, [sp, #392]
    add x2, sp, #160
    mov x3, x26
    add x4, sp, #128        // A(1) directly at [sp+128..159]!
    bl pe_hmac_sha256_raw

    mov x27, #0             // pos = 0
.Lprf12_lp:
    ldr x28, [sp, #408]
    cmp x27, x28
    b.hs .Lprf12_done
    // blk = HMAC-SHA256(secret, A(i) || full_seed)
    ldr x0, [sp, #384]
    ldr x1, [sp, #392]
    add x2, sp, #128
    ldr x3, [sp, #416]
    add x3, x3, #32
    add x4, sp, #96
    bl pe_hmac_sha256_raw

    ldr x9, [sp, #408]
    sub x9, x9, x27
    cmp x9, #32
    mov x10, #32
    csel x9, x10, x9, hi
    ldr x0, [sp, #400]
    add x0, x0, x27
    add x1, sp, #96
    mov x2, x9
    str x9, [sp, #424]
    bl pe_memcpy
    ldr x9, [sp, #424]
    add x27, x27, x9

    ldr x28, [sp, #408]
    cmp x27, x28
    b.hs .Lprf12_done
    // A(i+1) = HMAC-SHA256(secret, A(i))
    add x0, sp, #64
    add x1, sp, #128
    mov x2, #32
    bl pe_memcpy
    ldr x0, [sp, #384]
    ldr x1, [sp, #392]
    add x2, sp, #64
    mov x3, #32
    add x4, sp, #128
    bl pe_hmac_sha256_raw
    b .Lprf12_lp

.Lprf12_done:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #448
    ret

// ============================================================================
// 5. RFC 2246 TLS 1.0 / 1.1 PRF (P_MD5(S1) ^ P_SHA1(S2))
//    pe_tls10_prf(x0=secret, x1=slen, x2=label_cstr, x3=seed, x4=seed_len, x5=out, x6=out_len)
// ============================================================================
pe_tls10_prf:
    sub sp, sp, #640
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..95]: tmpA, [sp+96..127]: blk, [sp+128..383]: A||full_seed, [sp+384..511]: tmp_out(128B)
    // [sp+528..]: locals
    str x0, [sp, #528]      // secret
    str x1, [sp, #536]      // slen
    str x5, [sp, #544]      // out
    str x6, [sp, #552]      // out_len
    mov x23, x2
    mov x24, x3
    mov x25, x4

    mov x0, x23
    bl pe_strlen
    mov x26, x0
    // Place full_seed at [sp+160..] (leaving 32B before it for A at [sp+128..159] or [sp+144..159])
    add x0, sp, #160
    mov x1, x23
    mov x2, x26
    bl pe_memcpy
    add x0, sp, #160
    add x0, x0, x26
    mov x1, x24
    mov x2, x25
    bl pe_memcpy
    add x26, x26, x25
    str x26, [sp, #560]     // full_seed_len

    // half = (slen + 1) >> 1
    ldr x9, [sp, #536]
    add x10, x9, #1
    lsr x10, x10, #1
    str x10, [sp, #568]     // half
    // S1 = secret, len=half -> P_MD5 into out
    ldr x0, [sp, #528]
    mov x1, x10
    add x2, sp, #160
    mov x3, x26
    add x4, sp, #144        // A_md5 (16B) right before [sp+160]!
    bl pe_hmac_md5_raw

    mov x27, #0
.Lp10_md5:
    ldr x28, [sp, #552]
    cmp x27, x28
    b.hs .Lp10_sha1_init
    ldr x0, [sp, #528]
    ldr x1, [sp, #568]
    add x2, sp, #144
    ldr x3, [sp, #560]
    add x3, x3, #16
    add x4, sp, #96
    bl pe_hmac_md5_raw
    ldr x9, [sp, #552]
    sub x9, x9, x27
    cmp x9, #16
    mov x10, #16
    csel x9, x10, x9, hi
    ldr x0, [sp, #544]
    add x0, x0, x27
    add x1, sp, #96
    mov x2, x9
    str x9, [sp, #576]
    bl pe_memcpy
    ldr x9, [sp, #576]
    add x27, x27, x9
    ldr x28, [sp, #552]
    cmp x27, x28
    b.hs .Lp10_sha1_init
    add x0, sp, #64
    add x1, sp, #144
    mov x2, #16
    bl pe_memcpy
    ldr x0, [sp, #528]
    ldr x1, [sp, #568]
    add x2, sp, #64
    mov x3, #16
    add x4, sp, #144
    bl pe_hmac_md5_raw
    b .Lp10_md5

.Lp10_sha1_init:
    // S2 = secret + (slen - half), len=half -> P_SHA1 XORed into out!
    ldr x9, [sp, #536]
    ldr x10, [sp, #568]
    sub x9, x9, x10
    ldr x11, [sp, #528]
    add x11, x11, x9
    str x11, [sp, #584]     // S2 ptr
    mov x0, x11
    mov x1, x10
    add x2, sp, #160
    ldr x3, [sp, #560]
    add x4, sp, #140        // A_sha1 (20B) right before [sp+160]!
    bl pe_hmac_sha1_raw

    mov x27, #0
.Lp10_sha1:
    ldr x28, [sp, #552]
    cmp x27, x28
    b.hs .Lp10_done
    ldr x0, [sp, #584]
    ldr x1, [sp, #568]
    add x2, sp, #140
    ldr x3, [sp, #560]
    add x3, x3, #20
    add x4, sp, #96
    bl pe_hmac_sha1_raw
    ldr x9, [sp, #552]
    sub x9, x9, x27
    cmp x9, #20
    mov x10, #20
    csel x9, x10, x9, hi
    ldr x11, [sp, #544]
    add x11, x11, x27
    add x12, sp, #96
    mov x13, #0
1:  cmp x13, x9
    b.hs 2f
    ldrb w14, [x11, x13]
    ldrb w15, [x12, x13]
    eor w14, w14, w15
    strb w14, [x11, x13]
    add x13, x13, #1
    b 1b
2:  add x27, x27, x9
    ldr x28, [sp, #552]
    cmp x27, x28
    b.hs .Lp10_done
    add x0, sp, #64
    add x1, sp, #140
    mov x2, #20
    bl pe_memcpy
    ldr x0, [sp, #584]
    ldr x1, [sp, #568]
    add x2, sp, #64
    mov x3, #20
    add x4, sp, #140
    bl pe_hmac_sha1_raw
    b .Lp10_sha1

.Lp10_done:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #640
    ret

// ============================================================================
// 6. RFC 6101 SSL 3.0 PRF
//    pe_ssl3_prf(x0=secret, x1=slen, x2=seed, x3=seed_len, x4=out, x5=out_len)
// ============================================================================
pe_ssl3_prf:
    stp x29, x30, [sp, #-384]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..319]: scratch(256B), [sp+320..339]: sha1(20B), [sp+344..359]: md5(16B)
    mov x23, x0             // secret
    mov x24, x1             // slen
    mov x25, x2             // seed
    mov x26, x3             // seed_len
    str x4, [sp, #360]      // out
    str x5, [sp, #368]      // out_len
    mov x27, #0             // pos
    mov x28, #1             // k = 1, 2, 3...
.Lssl3_lp:
    ldr x9, [sp, #368]
    cmp x27, x9
    b.hs .Lssl3_done
    // Build k copies of ('A' + k - 1) || secret || seed at [sp+64]
    add w1, w28, #64        // 'A' - 1 + k
    add x0, sp, #64
    mov x2, x28
    bl pe_memset
    add x0, sp, #64
    add x0, x0, x28
    mov x1, x23
    mov x2, x24
    bl pe_memcpy
    add x0, sp, #64
    add x0, x0, x28
    add x0, x0, x24
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    add x0, sp, #64
    add x1, x28, x24
    add x1, x1, x26
    add x2, sp, #320
    bl pe_sha1_raw
    // MD5(secret || sha1_out[20])
    add x0, sp, #64
    mov x1, x23
    mov x2, x24
    bl pe_memcpy
    add x0, sp, #64
    add x0, x0, x24
    add x1, sp, #320
    mov x2, #20
    bl pe_memcpy
    add x0, sp, #64
    add x1, x24, #20
    add x2, sp, #344
    bl pe_md5_raw

    ldr x9, [sp, #368]
    sub x9, x9, x27
    cmp x9, #16
    mov x10, #16
    csel x9, x10, x9, hi
    ldr x0, [sp, #360]
    add x0, x0, x27
    add x1, sp, #344
    mov x2, x9
    str x9, [sp, #376]
    bl pe_memcpy
    ldr x9, [sp, #376]
    add x27, x27, x9
    add x28, x28, #1
    b .Lssl3_lp
.Lssl3_done:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #384
    ret

// ============================================================================
// 7. Callable Ed25519 pub & sign wrappers + PEM Base64 Decoder + X.509 Cert Builder
// ============================================================================
// pe_ed25519_pub_raw(x0=seed32, x1=pub32)
pe_ed25519_pub_raw:
    stp x29, x30, [sp, #-352]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    mov x23, x0
    mov x24, x1
    mov x0, x23
    mov x1, #32
    add x2, sp, #32
    mov x3, #0
    bl pe_sha512_raw
    ldrb w9, [sp, #32]
    and w9, w9, #248
    strb w9, [sp, #32]
    ldrb w9, [sp, #63]
    and w9, w9, #63
    orr w9, w9, #64
    strb w9, [sp, #63]
    add x0, sp, #96
    bl ed_base_pt
    add x0, sp, #224
    add x1, sp, #96
    add x2, sp, #32
    bl ed_scalarmult
    mov x0, x24
    add x1, sp, #224
    bl ed_encode
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #352
    ret

// pe_ed25519_sign_raw(x0=seed32, x1=msg, x2=mlen, x3=sig64)
pe_ed25519_sign_raw:
    sub sp, sp, #560
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x1             // msg
    mov x24, x2             // mlen
    mov x26, x3             // sig64
    // [sp+48..111]: h64, [sp+112..143]: pub32, [sp+144..207]: rhash64, [sp+208..239]: rsc32,
    // [sp+240..271]: ksc32, [sp+272..399]: B128, [sp+400..527]: pt128
    mov x1, #32
    add x2, sp, #48
    mov x3, #0
    bl pe_sha512_raw
    ldrb w9, [sp, #48]
    and w9, w9, #248
    strb w9, [sp, #48]
    ldrb w9, [sp, #79]
    and w9, w9, #63
    orr w9, w9, #64
    strb w9, [sp, #79]
    add x0, sp, #272
    bl ed_base_pt
    add x0, sp, #400
    add x1, sp, #272
    add x2, sp, #48
    bl ed_scalarmult
    add x0, sp, #112
    add x1, sp, #400
    bl ed_encode
    add x0, x24, #64
    blr x20
    mov x25, x0
    mov x0, x25
    add x1, sp, #80
    mov x2, #32
    bl pe_memcpy
    add x0, x25, #32
    mov x1, x23
    mov x2, x24
    bl pe_memcpy
    mov x0, x25
    add x1, x24, #32
    add x2, sp, #144
    mov x3, #0
    bl pe_sha512_raw
    add x0, sp, #208
    add x1, sp, #144
    bl ed_sc_reduce
    add x0, sp, #400
    add x1, sp, #272
    add x2, sp, #208
    bl ed_scalarmult
    mov x0, x26
    add x1, sp, #400
    bl ed_encode
    mov x0, x25
    mov x1, x26
    mov x2, #32
    bl pe_memcpy
    add x0, x25, #32
    add x1, sp, #112
    mov x2, #32
    bl pe_memcpy
    add x0, x25, #64
    mov x1, x23
    mov x2, x24
    bl pe_memcpy
    mov x0, x25
    add x1, x24, #64
    add x2, sp, #144
    mov x3, #0
    bl pe_sha512_raw
    add x0, sp, #240
    add x1, sp, #144
    bl ed_sc_reduce
    add x0, x26, #32
    add x1, sp, #240
    add x2, sp, #48
    add x3, sp, #208
    bl ed_sc_muladd
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #560
    ret

// pe_memeq(x0=a, x1=b, x2=len) -> x0=0 if equal, nonzero otherwise
pe_memeq:
    mov x9, #0
1:  cbz x2, 2f
    ldrb w10, [x0], #1
    ldrb w11, [x1], #1
    eor w10, w10, w11
    orr x9, x9, x10
    sub x2, x2, #1
    b 1b
2:  mov x0, x9
    ret

// pe_der_tlv(x0=ptr, x1=end) -> x0=tag (0..255, or -1 on error), x1=val_ptr, x2=val_len, x3=next_ptr
pe_der_tlv:
    cmp x0, x1
    b.hs .Ldtlv_err
    ldrb w9, [x0], #1       // tag
    cmp x0, x1
    b.hs .Ldtlv_err
    ldrb w10, [x0], #1      // len byte
    cmp w10, #0x80
    b.lo .Ldtlv_len_ok
    cmp w10, #0x81
    b.ne 1f
    cmp x0, x1
    b.hs .Ldtlv_err
    ldrb w10, [x0], #1
    cmp w10, #0x80
    b.lo .Ldtlv_err
    b .Ldtlv_len_ok
1:  cmp w10, #0x82
    b.ne .Ldtlv_err
    sub x11, x1, x0
    cmp x11, #2
    b.lo .Ldtlv_err
    ldrb w10, [x0], #1
    ldrb w12, [x0], #1
    orr w10, w12, w10, lsl #8
    cmp w10, #0x100
    b.lo .Ldtlv_err
.Ldtlv_len_ok:
    sub x11, x1, x0
    uxtw x2, w10
    cmp x2, x11
    b.hi .Ldtlv_err
    mov x1, x0
    add x3, x0, x2
    uxtw x0, w9
    ret
.Ldtlv_err:
    mov x0, #-1
    ret

// pe_pem_decode(x0=pem_cstr, x1=out, x2=max_len, x3=begin_hdr, x4=end_hdr) -> x0=decoded_len (>0) or -1
pe_pem_decode:
    cbz x0, .Lpem_err
.Lpem_find:
    ldrb w9, [x0]
    cbz w9, .Lpem_err
    mov x10, x0
    mov x11, x3
1:  ldrb w12, [x11], #1
    cbz w12, 2f
    ldrb w9, [x10], #1
    cmp w9, w12
    b.eq 1b
    b .Lpem_next_line
2:  ldrb w9, [x10], #1
    cmp w9, #' '
    b.eq 2b
    cmp w9, #'\t'
    b.eq 2b
    cmp w9, #'\r'
    b.eq 2b
    cmp w9, #'\n'
    b.ne .Lpem_next_line
    mov x0, x10
    b .Lpem_b64
.Lpem_next_line:
    ldrb w9, [x0], #1
    cbz w9, .Lpem_err
    cmp w9, #'\n'
    b.ne .Lpem_next_line
    b .Lpem_find

.Lpem_b64:
    mov x5, #0              // out_len
    mov w6, #0              // bitbuf
    mov w7, #0              // nbits
    mov w8, #0              // pad count
    mov w13, #0             // qcnt (total base64 + '=' chars)
    mov w14, #1             // at_bol
.Lpem_loop:
    ldrb w9, [x0]
    cbz w9, .Lpem_err       // EOF without END line
    cmp w9, #'\n'
    b.ne 1f
    add x0, x0, #1
    mov w14, #1
    b .Lpem_loop
1:  cmp w9, #' '
    b.eq 2f
    cmp w9, #'\t'
    b.eq 2f
    cmp w9, #'\r'
    b.ne 3f
2:  add x0, x0, #1
    mov w14, #0
    b .Lpem_loop
3:  cmp w9, #'-'
    b.ne 4f
    cbz w14, .Lpem_err      // '-' not at start of line
    mov x10, x0
    mov x11, x4
.Lpem_end_cmp:
    ldrb w12, [x11], #1
    cbz w12, .Lpem_end_ws
    ldrb w9, [x10], #1
    cmp w9, w12
    b.ne .Lpem_err
    b .Lpem_end_cmp
.Lpem_end_ws:
    ldrb w9, [x10], #1
    cmp w9, #' '
    b.eq .Lpem_end_ws
    cmp w9, #'\t'
    b.eq .Lpem_end_ws
    cmp w9, #'\r'
    b.eq .Lpem_end_ws
    cbz w9, .Lpem_finish
    cmp w9, #'\n'
    b.eq .Lpem_finish
    b .Lpem_err
4:  add x0, x0, #1
    mov w14, #0
    cmp w9, #'='
    b.ne 5f
    add w8, w8, #1
    cmp w8, #2
    b.hi .Lpem_err
    add w13, w13, #1
    b .Lpem_loop
5:  cbnz w8, .Lpem_err      // base64 char after '='
    cmp w9, #'A'
    b.lo 6f
    cmp w9, #'Z'
    b.hi 6f
    sub w10, w9, #'A'
    b 9f
6:  cmp w9, #'a'
    b.lo 7f
    cmp w9, #'z'
    b.hi 7f
    sub w10, w9, #71
    b 9f
7:  cmp w9, #'0'
    b.lo 8f
    cmp w9, #'9'
    b.hi 8f
    add w10, w9, #4
    b 9f
8:  cmp w9, #'+'
    b.ne .Lpem_slash
    mov w10, #62
    b 9f
.Lpem_slash:
    cmp w9, #'/'
    b.ne .Lpem_err
    mov w10, #63
9:  add w13, w13, #1
    lsl w6, w6, #6
    orr w6, w6, w10
    add w7, w7, #6
    cmp w7, #8
    b.lo .Lpem_loop
    sub w7, w7, #8
    lsr w11, w6, w7
    cmp x5, x2
    b.hs .Lpem_err          // overflow (> max_len)
    strb w11, [x1, x5]
    add x5, x5, #1
    b .Lpem_loop
.Lpem_finish:
    cbz x5, .Lpem_err       // empty body
    tst w13, #3
    b.ne .Lpem_err          // not multiple of 4 base64 chars
    mov w10, #1
    lsl w10, w10, w7
    sub w10, w10, #1
    tst w6, w10
    b.ne .Lpem_err          // non-zero padding bits
    mov x0, x5
    ret
.Lpem_err:
    mov x0, #-1
    ret

// pe_tls_setup_cert(x0=conn, x1=certPem, x2=keyPem) -> x0=0 (ok) or -1 (err)
// Populates conn+1040 (ed_seed[32]), conn+1072 (ed_pub[32]), conn+1104 (cert_der_len), conn+1112 (cert_der[])
pe_tls_setup_cert:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x23, x0             // conn
    mov x24, x1             // certPem
    mov x25, x2             // keyPem

    // 0. Use built-in self-signed cert only when both strings are empty
    mov w9, #0
    cbz x24, 1f
    ldrb w9, [x24]
1:  mov w10, #0
    cbz x25, 2f
    ldrb w10, [x25]
2:  orr w11, w9, w10
    cbz w11, .Lsc_auto
    cbz w9, .Lsc_fail
    cbz w10, .Lsc_fail

    // 1. Decode PKCS#8 Ed25519 private key PEM into [sp, #64..191]
    mov x0, x25
    add x1, sp, #64
    mov x2, #128
    adr x3, .Lpem_hdr_key
    adr x4, .Lpem_end_key
    bl pe_pem_decode
    cmp x0, #0
    b.lt .Lsc_fail

    // 2. Validate PKCS#8 DER: SEQUENCE { version(0|1), alg(Ed25519), OCTET STRING(04 20 <seed32>), [0]?, [1]? }
    add x26, sp, #64
    add x27, x26, x0
    mov x0, x26
    mov x1, x27
    bl pe_der_tlv
    cmp x0, #0x30
    b.ne .Lsc_fail
    cmp x3, x27
    b.ne .Lsc_fail
    mov x26, x1             // cur
    add x27, x1, x2         // seq_end

    // 2a. version: INTEGER 0 or 1
    mov x0, x26
    mov x1, x27
    bl pe_der_tlv
    cmp x0, #0x02
    b.ne .Lsc_fail
    cmp x2, #1
    b.ne .Lsc_fail
    ldrb w28, [x1]
    cmp w28, #1
    b.hi .Lsc_fail
    mov x26, x3

    // 2b. privateKeyAlgorithm: SEQUENCE { OID 1.3.101.112 } (exact 5 bytes: 06 03 2b 65 70)
    mov x0, x26
    mov x1, x27
    bl pe_der_tlv
    cmp x0, #0x30
    b.ne .Lsc_fail
    cmp x2, #5
    b.ne .Lsc_fail
    mov x26, x3
    mov x0, x1
    adr x1, .Led25519_spki_hdr
    add x1, x1, #2
    mov x2, #5
    bl pe_memeq
    cbnz x0, .Lsc_fail

    // 2c. privateKey: OCTET STRING(34) { 04 20 <32-byte seed> }
    mov x0, x26
    mov x1, x27
    bl pe_der_tlv
    cmp x0, #0x04
    b.ne .Lsc_fail
    cmp x2, #34
    b.ne .Lsc_fail
    ldrb w9, [x1, #0]
    cmp w9, #0x04
    b.ne .Lsc_fail
    ldrb w9, [x1, #1]
    cmp w9, #0x20
    b.ne .Lsc_fail
    mov x26, x3
    add x0, x23, #1040
    add x1, x1, #2
    mov x2, #32
    bl pe_memcpy
    add x0, x23, #1040
    add x1, x23, #1072
    bl pe_ed25519_pub_raw

    // 2d. Optional attributes [0] (0xA0) and v2 publicKey [1] (0x81)
    cmp x26, x27
    b.eq .Lsc_key_ok
    mov x0, x26
    mov x1, x27
    bl pe_der_tlv
    cmp x0, #0xA0
    b.ne .Lsc_chk_pub
    mov x26, x3
    cmp x26, x27
    b.eq .Lsc_key_ok
    mov x0, x26
    mov x1, x27
    bl pe_der_tlv
.Lsc_chk_pub:
    cmp w28, #1
    b.ne .Lsc_fail
    cmp x0, #0x81
    b.ne .Lsc_fail
    cmp x2, #33
    b.ne .Lsc_fail
    ldrb w9, [x1, #0]
    cbnz w9, .Lsc_fail
    cmp x3, x27
    b.ne .Lsc_fail
    add x0, x1, #1
    add x1, x23, #1072
    mov x2, #32
    bl pe_memeq
    cbnz x0, .Lsc_fail

.Lsc_key_ok:
    // 3. Decode X.509 DER cert PEM into conn+1112 (max 1024 bytes)
    mov x0, x24
    add x1, x23, #1112
    mov x2, #1024
    adr x3, .Lpem_hdr_cert
    adr x4, .Lpem_end_cert
    bl pe_pem_decode
    cmp x0, #0
    b.lt .Lsc_fail
    mov x28, x0             // cert_der_len

    // 4. Parse X.509 DER and verify Ed25519 SubjectPublicKeyInfo matches conn+1072
    add x0, x23, #1112
    add x27, x0, x28        // cert_end
    mov x1, x27
    bl pe_der_tlv           // outer Certificate SEQUENCE
    cmp x0, #0x30
    b.ne .Lsc_fail
    cmp x3, x27
    b.ne .Lsc_fail
    add x27, x1, x2         // c_end
    mov x0, x1
    mov x1, x27
    bl pe_der_tlv           // tbsCertificate SEQUENCE
    cmp x0, #0x30
    b.ne .Lsc_fail
    mov x26, x1             // tbs_val
    add x25, x1, x2         // tbs_end
    mov x0, x3
    mov x1, x27
    bl pe_der_tlv           // signatureAlgorithm SEQUENCE
    cmp x0, #0x30
    b.ne .Lsc_fail
    mov x0, x3
    mov x1, x27
    bl pe_der_tlv           // signatureValue BIT STRING
    cmp x0, #0x03
    b.ne .Lsc_fail
    cmp x3, x27
    b.ne .Lsc_fail
    cbz x2, .Lsc_fail       // BIT STRING must have >= 1 byte (unused-bits octet)
    ldrb w9, [x1]
    cmp w9, #7
    b.hi .Lsc_fail          // unused-bits must be 0..7
    cmp x2, #1
    b.ne 5f
    cbnz w9, .Lsc_fail      // 1-byte BIT STRING must have 0 unused bits

    // Walk TBSCertificate: optional [0] version, serialNumber (0x02), 4x SEQUENCE, SPKI (0x30), optional [1]/[2]/[3]
5:  mov x0, x26
    mov x1, x25
    bl pe_der_tlv
    cmp x0, #0xA0
    b.ne 3f
    mov x26, x3             // save next_ptr after [0]
    mov x0, x1
    add x27, x1, x2         // end of [0]
    mov x1, x27
    bl pe_der_tlv           // EXPLICIT INTEGER version (0..2)
    cmp x0, #0x02
    b.ne .Lsc_fail
    cmp x2, #1
    b.ne .Lsc_fail
    cmp x3, x27
    b.ne .Lsc_fail
    ldrb w9, [x1]
    cmp w9, #2
    b.hi .Lsc_fail
    mov x0, x26
    mov x1, x25
    bl pe_der_tlv
3:  cmp x0, #0x02
    b.ne .Lsc_fail
    cbz x2, .Lsc_fail       // serialNumber INTEGER cannot be empty
    mov x26, x3
    mov x27, #4
4:  mov x0, x26
    mov x1, x25
    bl pe_der_tlv
    cmp x0, #0x30
    b.ne .Lsc_fail
    mov x26, x3
    subs x27, x27, #1
    b.ne 4b
    mov x0, x26
    mov x1, x25
    bl pe_der_tlv           // subjectPublicKeyInfo SEQUENCE
    cmp x0, #0x30
    b.ne .Lsc_fail
    cmp x2, #42
    b.ne .Lsc_fail
    mov x26, x1             // spki_val
    mov x27, x3             // spki_next
    mov x0, x26
    adr x1, .Led25519_spki_hdr
    mov x2, #10
    bl pe_memeq
    cbnz x0, .Lsc_fail
    add x0, x26, #10
    add x1, x23, #1072
    mov x2, #32
    bl pe_memeq
    cbnz x0, .Lsc_fail

    // Validate optional trailing TBSCertificate fields ([1]=0x81, [2]=0x82, [3]=0xA3) in order up to tbs_end
    mov x26, #0             // last_tag
6:  cmp x27, x25
    b.eq 7f
    mov x0, x27
    mov x1, x25
    bl pe_der_tlv
    cmp x0, x26
    b.le .Lsc_fail          // also rejects x0 == -1
    cmp x0, #0x81
    b.eq 8f
    cmp x0, #0x82
    b.eq 8f
    cmp x0, #0xA3
    b.ne .Lsc_fail
8:  mov x26, x0
    mov x27, x3
    b 6b
7:
    str x28, [x23, #1104]
    mov x0, #0
    b .Lsc_ret

.Lsc_auto:
    // Auto-build 277-byte RFC 5280 Ed25519 self-signed X.509 v3 DER cert!
    add x0, x23, #1040
    mov x1, #32
    bl pe_getrandom
    add x0, x23, #1040
    add x1, x23, #1072
    bl pe_ed25519_pub_raw
    add x26, x23, #1112
    mov w9, #0x30
    strb w9, [x26, #0]
    mov w9, #0x82
    strb w9, [x26, #1]
    mov w9, #0x01
    strb w9, [x26, #2]
    mov w9, #0x11
    strb w9, [x26, #3]
    add x0, x26, #4
    adr x1, .Lx509_tbs_tmpl
    mov x2, #199
    bl pe_memcpy
    // Plug ed_pub[32] at offset 4 + 115 = 119
    add x0, x26, #119
    add x1, x23, #1072
    mov x2, #32
    bl pe_memcpy
    // Append signatureAlgorithm + BIT STRING header (10B) at offset 203
    add x0, x26, #203
    adr x1, .Lx509_sig_hdr
    mov x2, #10
    bl pe_memcpy
    // Sign TBS (199B at x26+4) with Ed25519 -> sig64 at x26+213
    add x0, x23, #1040
    add x1, x26, #4
    mov x2, #199
    add x3, x26, #213
    bl pe_ed25519_sign_raw
    mov x9, #277
    str x9, [x23, #1104]
    mov x0, #0
    b .Lsc_ret

.Lsc_fail:
    cbz x23, 9f
    add x0, x23, #1040
    mov w1, #0
    mov x2, #1096
    bl pe_memset
9:  mov x0, #-1
.Lsc_ret:
    mov x24, x0             // preserve return value across pe_memset
    add x0, sp, #64
    mov w1, #0
    mov x2, #128
    bl pe_memset
    mov x0, x24
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #224
    ret

.Lpem_hdr_cert:
    .asciz "-----BEGIN CERTIFICATE-----"
.Lpem_end_cert:
    .asciz "-----END CERTIFICATE-----"
.Lpem_hdr_key:
    .asciz "-----BEGIN PRIVATE KEY-----"
.Lpem_end_key:
    .asciz "-----END PRIVATE KEY-----"
.Led25519_spki_hdr:
    .byte 0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00
.p2align 2

// RFC 5280 Ed25519 self-signed X.509 v3 TBS template (199 bytes, validity 2020-2049, CN=luma)
.Lx509_tbs_tmpl:
    .byte 0x30,0x81,0xc4,0xa0,0x03,0x02,0x01,0x02,0x02,0x14,0x3b,0xb6,0x7f,0xd8,0x19,0xea
    .byte 0x25,0x48,0x69,0x38,0x15,0x87,0x57,0x51,0xa4,0x7e,0x4b,0x26,0x42,0x42,0x30,0x05
    .byte 0x06,0x03,0x2b,0x65,0x70,0x30,0x0f,0x31,0x0d,0x30,0x0b,0x06,0x03,0x55,0x04,0x03
    .byte 0x0c,0x04,0x6c,0x75,0x6d,0x61,0x30,0x1e,0x17,0x0d,0x32,0x30,0x30,0x31,0x30,0x31
    .byte 0x30,0x30,0x30,0x30,0x30,0x30,0x5a,0x17,0x0d,0x34,0x39,0x31,0x32,0x33,0x31,0x32
    .byte 0x33,0x35,0x39,0x35,0x39,0x5a,0x30,0x0f,0x31,0x0d,0x30,0x0b,0x06,0x03,0x55,0x04
    .byte 0x03,0x0c,0x04,0x6c,0x75,0x6d,0x61,0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70
    .byte 0x03,0x21,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00
    .byte 0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00
    .byte 0x00,0x00,0x00,0xa3,0x32,0x30,0x30,0x30,0x1d,0x06,0x03,0x55,0x1d,0x0e,0x04,0x16
    .byte 0x04,0x14,0x46,0xf5,0x1f,0xe6,0x7e,0x50,0x8f,0x80,0xfd,0x8f,0xb6,0x82,0x22,0x7a
    .byte 0xd0,0xf7,0x5e,0xe3,0xca,0x9f,0x30,0x0f,0x06,0x03,0x55,0x1d,0x13,0x01,0x01,0xff
    .byte 0x04,0x05,0x30,0x03,0x01,0x01,0xff
.Lx509_sig_hdr:
    .byte 0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x41,0x00
.p2align 2
