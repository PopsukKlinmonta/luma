// compiler/backend/arm64/prod_ext/aead.s
// 100% Pure ARM64 Assembly:
//   - Hardware ARMv8 AES-128 & AES-256 (aese/aesmc/aesd/aesimc) + 4-block pipelined CTR + HW pmull/pmull2 GHASH!
//   - Hardware AES-CBC (for SSL 3.0 / TLS 1.0-1.2 / DTLS 1.0)
//   - 4-block NEON SIMD ChaCha20 + 64-bit Poly1305 (RFC 8439)
//   - RC4-128 (opt-in legacy SSL 2.0 / SSL 3.0 / TLS 1.0)

// ============================================================================
// 1. Hardware AES-128 & AES-256 Key Schedule (using ARMv8 `aese` for SubWord!)
// ============================================================================
// pe_need_aes: every operation that uses AES calls this first, while x21 and x22 still hold
// the state block and the system. Ends the program if the processor has no AES instructions.
// Clobbers x8, x9, x10 and x11.
pe_need_aes:
    mov x11, x30
    add x8, x21, #PE_HWCAP
    bl pe_hwcap
    mov x30, x11
    tbnz x9, #HWCAP_BIT_AES, 1f
    tbz x9, #HWCAP_BIT_UNKNOWN, .Laes_missing
1:  ret
.Laes_missing:
    // There is no software version. A table would leak the key through its timing.
    mov x0, #2
    adr x1, .Laes_missing_text
    mov x2, #.Laes_missing_end - .Laes_missing_text
    mov x8, #64                 // write
    svc #0
    mov x0, #101
    mov x8, #94                 // exit_group
    svc #0
.Laes_missing_text:
    .ascii "error: this processor has no AES instructions, which AES and TLS need on ARM64\n"
.Laes_missing_end:
    .p2align 2

// pe_aes_keyexp(x0=key_ptr, x1=rk_out[240B], x2=is256)
// Uses ARMv8 hardware `aese v0.16b, v31.16b` (with v31=0) to perform SubBytes in 1 cycle!
pe_aes_keyexp:
    movi v31.16b, #0
    adr x9, .Laes_rcon
    cbnz x2, .Laes_k256

    // --- AES-128 (10 rounds -> 11 round keys = 176 bytes) ---
    ldr q0, [x0]
    str q0, [x1]
    mov x3, #0
1:  // SubWord(RotWord(w[3])) using hardware aese!
    // Extract word 3 into all 4 lanes of v1, apply aese(v1, 0), shift-rows is identity on identical words!
    dup v1.4s, v0.s[3]
    aese v1.16b, v31.16b
    umov w4, v1.s[0]
    ror w4, w4, #8              // RotWord (SubBytes commutes with RotWord!)
    ldrb w5, [x9, x3]
    eor w4, w4, w5              // XOR rcon[i]
    umov w6, v0.s[0]
    eor w6, w6, w4
    umov w7, v0.s[1]
    eor w7, w7, w6
    umov w8, v0.s[2]
    eor w8, w8, w7
    umov w10, v0.s[3]
    eor w10, w10, w8
    ins v0.s[0], w6
    ins v0.s[1], w7
    ins v0.s[2], w8
    ins v0.s[3], w10
    add x3, x3, #1
    add x11, x1, x3, lsl #4
    str q0, [x11]
    cmp x3, #10
    b.lo 1b
    ret

.Laes_k256:
    // --- AES-256 (14 rounds -> 15 round keys = 240 bytes) ---
    ldp q0, q1, [x0]
    stp q0, q1, [x1]
    mov x3, #0                  // pair index 0..6
    add x11, x1, #32
2:  // Even round key: RotWord(SubWord(v1.s[3])) ^ rcon[x3]
    dup v2.4s, v1.s[3]
    aese v2.16b, v31.16b
    umov w4, v2.s[0]
    ror w4, w4, #8
    ldrb w5, [x9, x3]
    eor w4, w4, w5
    umov w6, v0.s[0]
    eor w6, w6, w4
    umov w7, v0.s[1]
    eor w7, w7, w6
    umov w8, v0.s[2]
    eor w8, w8, w7
    umov w10, v0.s[3]
    eor w10, w10, w8
    ins v0.s[0], w6
    ins v0.s[1], w7
    ins v0.s[2], w8
    ins v0.s[3], w10
    str q0, [x11], #16
    add x3, x3, #1
    cmp x3, #7
    b.hs 3f
    // Odd round key: SubWord(v0.s[3]) (no RotWord, no rcon)
    dup v2.4s, v0.s[3]
    aese v2.16b, v31.16b
    umov w4, v2.s[0]
    umov w6, v1.s[0]
    eor w6, w6, w4
    umov w7, v1.s[1]
    eor w7, w7, w6
    umov w8, v1.s[2]
    eor w8, w8, w7
    umov w10, v1.s[3]
    eor w10, w10, w8
    ins v1.s[0], w6
    ins v1.s[1], w7
    ins v1.s[2], w8
    ins v1.s[3], w10
    str q1, [x11], #16
    b 2b
3:  ret

.p2align 4
.Laes_rcon:
    .byte 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36
.p2align 2

// pe_aes_enc1(v0=block, x0=rk, x1=rounds(10 or 14)) -> v0=encrypted
pe_aes_enc1:
    mov x2, x0
    sub x3, x1, #1
1:  ldr q1, [x2], #16
    aese v0.16b, v1.16b
    aesmc v0.16b, v0.16b
    subs x3, x3, #1
    b.ne 1b
    ldp q1, q2, [x2]
    aese v0.16b, v1.16b
    eor v0.16b, v0.16b, v2.16b
    ret

// pe_aes_enc4(v0..v3=4 blocks, x0=rk, x1=rounds) -> v0..v3 encrypted (4-wide pipelined!)
pe_aes_enc4:
    mov x2, x0
    sub x3, x1, #1
1:  ldr q4, [x2], #16
    aese v0.16b, v4.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v4.16b
    aesmc v1.16b, v1.16b
    aese v2.16b, v4.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v4.16b
    aesmc v3.16b, v3.16b
    subs x3, x3, #1
    b.ne 1b
    ldp q4, q5, [x2]
    aese v0.16b, v4.16b
    aese v1.16b, v4.16b
    aese v2.16b, v4.16b
    aese v3.16b, v4.16b
    eor v0.16b, v0.16b, v5.16b
    eor v1.16b, v1.16b, v5.16b
    eor v2.16b, v2.16b, v5.16b
    eor v3.16b, v3.16b, v5.16b
    ret

// ============================================================================
// 2. Hardware ARMv8 PMULL GHASH (1-block & 4-block aggregated!)
// ============================================================================
// pe_ghash_bswap(v0) -> v0 byte-reversed (16 bytes)
// Inline: rev64 v0.16b, v0.16b ; ext v0.16b, v0.16b, v0.16b, #8

// pe_ghash_reduce(v4=lo128, v5=hi128) -> v4=reduced GF(2^128) product (100% NEON, 0 GPR crossings!)
// Exact reflected GCM reduction: shift 256-bit [v5:v4] left by 1, then 2x PMULL mod 0xc200000000000000!
pe_ghash_reduce:
    // Shift 256-bit [v5:v4] left by 1 bit completely inside NEON:
    shl  v6.2d, v4.2d, #1
    ushr v7.2d, v4.2d, #63          // {l0>>63, l1>>63}
    movi v31.16b, #0
    ext  v30.16b, v31.16b, v7.16b, #8 // {0, l0>>63}
    orr  v4.16b, v6.16b, v30.16b    // r0, r1
    shl  v6.2d, v5.2d, #1
    ushr v30.2d, v5.2d, #63         // {h0>>63, h1>>63}
    ext  v7.16b, v7.16b, v30.16b, #8 // {l1>>63, h0>>63}
    orr  v5.16b, v6.16b, v7.16b     // r2, r3
    // Load K = 0xc200000000000000 into v31.d[0]
    adr  x8, .Lghash_poly
    ldr  q31, [x8]
    pmull v6.1q, v4.1d, v31.1d
    ext   v4.16b, v4.16b, v4.16b, #8
    eor   v4.16b, v4.16b, v6.16b
    pmull v6.1q, v4.1d, v31.1d
    ext   v4.16b, v4.16b, v4.16b, #8
    eor   v4.16b, v4.16b, v6.16b
    eor   v4.16b, v4.16b, v5.16b
    ret

.p2align 4
.Lghash_poly:
    .quad 0xc200000000000000, 0x0000000000000000
    .quad 0x0000000000000001, 0xc200000000000000
.Lgcm_c1234:
    .long 0, 0, 0, 1
    .long 0, 0, 0, 2
    .long 0, 0, 0, 3
    .long 0, 0, 0, 4

// pe_ghash_mul(v0=a, v1=b) -> v0=a*b in GF(2^128) (clobbers v4..v7, x8..x15)
pe_ghash_mul:
    stp x29, x30, [sp, #-16]!
    pmull  v4.1q, v0.1d, v1.1d      // lo = a0*b0
    pmull2 v5.1q, v0.2d, v1.2d      // hi = a1*b1
    ext    v6.16b, v1.16b, v1.16b, #8
    pmull  v7.1q, v0.1d, v6.1d      // a0*b1
    pmull2 v6.1q, v0.2d, v6.2d      // a1*b0
    eor    v7.16b, v7.16b, v6.16b   // mid = a0*b1 ^ a1*b0
    movi   v6.16b, #0
    ext    v3.16b, v6.16b, v7.16b, #8
    ext    v7.16b, v7.16b, v6.16b, #8
    eor    v4.16b, v4.16b, v3.16b
    eor    v5.16b, v5.16b, v7.16b
    bl     pe_ghash_reduce
    mov    v0.16b, v4.16b
    ldp x29, x30, [sp], #16
    ret

// pe_aes_gcm_raw(x0=key, x1=is256, x2=iv12, x3=aad, x4=aad_len,
//                [sp+0]=in, [sp+8]=in_len, [sp+16]=out, [sp+24]=tag16, [sp+32]=is_dec) -> x0=in_len or -1
pe_aes_gcm_raw:
    sub sp, sp, #512
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // Caller extra args are at [x29 + 512 + 0..32]!
    // Stack layout:
    //   [sp+64..303]:  rk[240B]
    //   [sp+304..319]: J0 / ctr_buf (16B)
    //   [sp+320..335]: tag_mask (16B)
    //   [sp+336..399]: H1, H2, H3, H4 (64B)
    //   [sp+400..415]: g_acc (16B)
    //   [sp+416..431]: tmp16 (16B)
    //   [sp+432]:      rounds (10 or 14)
    //   [sp+440]:      aad_len
    //   [sp+448]:      in_ptr
    //   [sp+456]:      in_len
    //   [sp+464]:      out_ptr
    //   [sp+472]:      tag_ptr
    //   [sp+480]:      is_dec
    //   [sp+488]:      iv_ptr
    mov x9, #10
    mov x10, #14
    cmp x1, #0
    csel x9, x10, x9, ne
    str x9,  [sp, #432]
    str x4,  [sp, #440]
    str x2,  [sp, #488]
    mov x23, x3                 // aad_ptr
    mov x24, x4                 // aad_len
    ldr x9,  [x29, #512]
    str x9,  [sp, #448]         // in_ptr
    ldr x9,  [x29, #520]
    str x9,  [sp, #456]         // in_len
    ldr x9,  [x29, #528]
    str x9,  [sp, #464]         // out_ptr
    ldr x9,  [x29, #536]
    str x9,  [sp, #472]         // tag_ptr
    ldr x9,  [x29, #544]
    str x9,  [sp, #480]         // is_dec

    // 1. Expand AES key into [sp+64]
    mov x2, x1                  // is256
    add x1, sp, #64
    bl pe_aes_keyexp

    // 2. Compute H1 = bswap(AES(0)), H2 = H1^2, H3 = H2*H1, H4 = H3*H1
    movi v0.16b, #0
    add x0, sp, #64
    ldr x1, [sp, #432]
    bl pe_aes_enc1
    rev64 v0.16b, v0.16b
    ext v0.16b, v0.16b, v0.16b, #8
    str q0, [sp, #336]          // H1
    mov v1.16b, v0.16b
    bl pe_ghash_mul
    str q0, [sp, #352]          // H2
    ldr q1, [sp, #336]
    bl pe_ghash_mul
    str q0, [sp, #368]          // H3
    ldr q1, [sp, #336]
    bl pe_ghash_mul
    str q0, [sp, #384]          // H4

    // 3. J0 = IV12 || 0x00000001; tag_mask = AES(J0)
    ldr x9, [sp, #488]
    ldr x10, [x9, #0]
    ldr w11, [x9, #8]
    str x10, [sp, #304]
    str w11, [sp, #312]
    mov w12, #0x01000000        // big-endian 1
    str w12, [sp, #316]
    ldr q0, [sp, #304]
    add x0, sp, #64
    ldr x1, [sp, #432]
    bl pe_aes_enc1
    str q0, [sp, #320]          // tag_mask

    // 4. GHASH AAD
    movi v0.16b, #0
    str q0, [sp, #400]          // g_acc = 0
.Lgcm_aad_loop:
    cmp x24, #16
    b.lo .Lgcm_aad_rem
    ldr q0, [x23], #16
    rev64 v0.16b, v0.16b
    ext v0.16b, v0.16b, v0.16b, #8
    ldr q1, [sp, #400]
    eor v0.16b, v0.16b, v1.16b
    ldr q1, [sp, #336]
    bl pe_ghash_mul
    str q0, [sp, #400]
    sub x24, x24, #16
    b .Lgcm_aad_loop

.Lgcm_aad_rem:
    cbz x24, .Lgcm_ctr_start
    add x0, sp, #416
    mov w1, #0
    mov x2, #16
    bl pe_memset
    add x0, sp, #416
    mov x1, x23
    mov x2, x24
    bl pe_memcpy
    ldr q0, [sp, #416]
    rev64 v0.16b, v0.16b
    ext v0.16b, v0.16b, v0.16b, #8
    ldr q1, [sp, #400]
    eor v0.16b, v0.16b, v1.16b
    ldr q1, [sp, #336]
    bl pe_ghash_mul
    str q0, [sp, #400]


.Lgcm_ctr_start:
    ldr x23, [sp, #448]         // in
    ldr x24, [sp, #456]         // rem
    ldr x25, [sp, #464]         // out
    ldr x26, [sp, #480]         // is_dec
    mov w27, #2                 // ctr = 2
    ldr x28, [sp, #432]         // rounds

    // Fast path for AES-128 (rounds == 10) & rem >= 192:
    // 8-Block (128B) Aggregated Karatsuba PMULL GHASH + Stitched AES-128-CTR (1 reduction / 128B!)
    cmp x28, #10
    b.ne .Lgcm_4blk_gen
    cmp x24, #192
    b.lo .Lgcm_4blk_gen

    // Stack frame: [sp+0..63]=d8..d15, [sp+64..191]=preshifted H8,H7,H6,H5,H4,H3,H2,H1 (128B),
    //              [sp+192..255]=H_xor pairs {H8x,H7x},{H6x,H5x},{H4x,H3x},{H2x,H1x} (64B)
    // Original sp is at [sp + 256]!
    sub sp, sp, #256
    stp d8,  d9,  [sp, #0]
    stp d10, d11, [sp, #16]
    stp d12, d13, [sp, #32]
    stp d14, d15, [sp, #48]
    add x15, sp, #64            // base of pre-shifted H table!

    // Compute H5..H8 from H4 (at [sp_orig + 384] = [sp + 640]) & H1 (at [sp_orig + 336] = [sp + 592])
    ldr q0, [sp, #640]          // H4
    ldr q1, [sp, #592]          // H1
    bl pe_ghash_mul             // H5
    str q0, [x15, #48]          // temp H5
    ldr q1, [sp, #592]
    bl pe_ghash_mul             // H6
    str q0, [x15, #32]          // temp H6
    ldr q1, [sp, #592]
    bl pe_ghash_mul             // H7
    str q0, [x15, #16]          // temp H7
    ldr q1, [sp, #592]
    bl pe_ghash_mul             // H8
    str q0, [x15, #0]           // temp H8

    // Copy H4, H3, H2, H1 into [x15 + 64, 80, 96, 112]
    ldr q0, [sp, #640]          // H4
    str q0, [x15, #64]
    ldr q0, [sp, #624]          // H3
    str q0, [x15, #80]
    ldr q0, [sp, #608]          // H2
    str q0, [x15, #96]
    ldr q0, [sp, #592]          // H1
    str q0, [x15, #112]

    // Pre-shift all 8 H powers [x15 + 0..112] left by 1 bit mod P(x)!
    adr x8, .Lghash_poly
    ldp q31, q7, [x8]           // q31=(0xc2<<56, 0), q7=(1, 0xc2<<56)
    movi v30.16b, #0
    ldr q0, [x15, #0]
    shl  v4.2d, v0.2d, #1
    ushr v5.2d, v0.2d, #63
    ext  v6.16b, v30.16b, v5.16b, #8
    orr  v4.16b, v4.16b, v6.16b
    sshr v5.2d, v0.2d, #63
    dup  v5.2d, v5.d[1]
    and  v5.16b, v5.16b, v7.16b
    eor  v0.16b, v4.16b, v5.16b
    str  q0, [x15, #0]
    ldr q0, [x15, #16]
    shl  v4.2d, v0.2d, #1
    ushr v5.2d, v0.2d, #63
    ext  v6.16b, v30.16b, v5.16b, #8
    orr  v4.16b, v4.16b, v6.16b
    sshr v5.2d, v0.2d, #63
    dup  v5.2d, v5.d[1]
    and  v5.16b, v5.16b, v7.16b
    eor  v0.16b, v4.16b, v5.16b
    str  q0, [x15, #16]
    ldr q0, [x15, #32]
    shl  v4.2d, v0.2d, #1
    ushr v5.2d, v0.2d, #63
    ext  v6.16b, v30.16b, v5.16b, #8
    orr  v4.16b, v4.16b, v6.16b
    sshr v5.2d, v0.2d, #63
    dup  v5.2d, v5.d[1]
    and  v5.16b, v5.16b, v7.16b
    eor  v0.16b, v4.16b, v5.16b
    str  q0, [x15, #32]
    ldr q0, [x15, #48]
    shl  v4.2d, v0.2d, #1
    ushr v5.2d, v0.2d, #63
    ext  v6.16b, v30.16b, v5.16b, #8
    orr  v4.16b, v4.16b, v6.16b
    sshr v5.2d, v0.2d, #63
    dup  v5.2d, v5.d[1]
    and  v5.16b, v5.16b, v7.16b
    eor  v0.16b, v4.16b, v5.16b
    str  q0, [x15, #48]
    ldr q0, [x15, #64]
    shl  v4.2d, v0.2d, #1
    ushr v5.2d, v0.2d, #63
    ext  v6.16b, v30.16b, v5.16b, #8
    orr  v4.16b, v4.16b, v6.16b
    sshr v5.2d, v0.2d, #63
    dup  v5.2d, v5.d[1]
    and  v5.16b, v5.16b, v7.16b
    eor  v0.16b, v4.16b, v5.16b
    str  q0, [x15, #64]
    ldr q0, [x15, #80]
    shl  v4.2d, v0.2d, #1
    ushr v5.2d, v0.2d, #63
    ext  v6.16b, v30.16b, v5.16b, #8
    orr  v4.16b, v4.16b, v6.16b
    sshr v5.2d, v0.2d, #63
    dup  v5.2d, v5.d[1]
    and  v5.16b, v5.16b, v7.16b
    eor  v0.16b, v4.16b, v5.16b
    str  q0, [x15, #80]
    ldr q0, [x15, #96]
    shl  v4.2d, v0.2d, #1
    ushr v5.2d, v0.2d, #63
    ext  v6.16b, v30.16b, v5.16b, #8
    orr  v4.16b, v4.16b, v6.16b
    sshr v5.2d, v0.2d, #63
    dup  v5.2d, v5.d[1]
    and  v5.16b, v5.16b, v7.16b
    eor  v0.16b, v4.16b, v5.16b
    str  q0, [x15, #96]
    ldr q0, [x15, #112]
    shl  v4.2d, v0.2d, #1
    ushr v5.2d, v0.2d, #63
    ext  v6.16b, v30.16b, v5.16b, #8
    orr  v4.16b, v4.16b, v6.16b
    sshr v5.2d, v0.2d, #63
    dup  v5.2d, v5.d[1]
    and  v5.16b, v5.16b, v7.16b
    eor  v0.16b, v4.16b, v5.16b
    str  q0, [x15, #112]
    ldp q0, q1, [x15, #0]
    ext v4.16b, v0.16b, v0.16b, #8
    eor v0.16b, v0.16b, v4.16b
    ext v5.16b, v1.16b, v1.16b, #8
    eor v1.16b, v1.16b, v5.16b
    trn1 v0.2d, v0.2d, v1.2d
    str q0, [x15, #128]
    ldp q0, q1, [x15, #32]
    ext v4.16b, v0.16b, v0.16b, #8
    eor v0.16b, v0.16b, v4.16b
    ext v5.16b, v1.16b, v1.16b, #8
    eor v1.16b, v1.16b, v5.16b
    trn1 v0.2d, v0.2d, v1.2d
    str q0, [x15, #144]
    ldp q0, q1, [x15, #64]
    ext v4.16b, v0.16b, v0.16b, #8
    eor v0.16b, v0.16b, v4.16b
    ext v5.16b, v1.16b, v1.16b, #8
    eor v1.16b, v1.16b, v5.16b
    trn1 v0.2d, v0.2d, v1.2d
    str q0, [x15, #160]
    ldp q0, q1, [x15, #96]
    ext v4.16b, v0.16b, v0.16b, #8
    eor v0.16b, v0.16b, v4.16b
    ext v5.16b, v1.16b, v1.16b, #8
    eor v1.16b, v1.16b, v5.16b
    trn1 v0.2d, v0.2d, v1.2d
    str q0, [x15, #176]
    // Preload ALL 11 AES-128 round keys into v8..v18! (orig rk[0] at sp_orig + 64 = sp + 320)
    add x0, sp, #320
    ldp q8,  q9,  [x0, #0]
    ldp q10, q11, [x0, #32]
    ldp q12, q13, [x0, #64]
    ldp q14, q15, [x0, #96]
    ldp q16, q17, [x0, #128]
    ldr q18, [x0, #160]

    // Load J0 (sp_orig+304 = sp+560), g_acc (sp_orig+400 = sp+656)
    ldr q19, [sp, #560]
    rev32 v19.16b, v19.16b
    ins v19.s[3], w27
    ldr q24, [sp, #656]
    adr x14, .Lgcm_c1234

    // --- PROLOGUE: Encrypt first 4 blocks (64B) into v25..v28 ---
    ldp q4, q5, [x14, #0]
    ldp q6, q7, [x14, #32]
    rev32 v0.16b, v19.16b
    add v1.4s, v19.4s, v4.4s
    add v2.4s, v19.4s, v5.4s
    add v3.4s, v19.4s, v6.4s
    add v19.4s, v19.4s, v7.4s
    rev32 v1.16b, v1.16b
    rev32 v2.16b, v2.16b
    rev32 v3.16b, v3.16b
    add w27, w27, #4
    aese v0.16b, v8.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v8.16b
    aesmc v1.16b, v1.16b
    aese v2.16b, v8.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v8.16b
    aesmc v3.16b, v3.16b
    aese v0.16b, v9.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v9.16b
    aesmc v1.16b, v1.16b
    aese v2.16b, v9.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v9.16b
    aesmc v3.16b, v3.16b
    aese v0.16b, v10.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v10.16b
    aesmc v1.16b, v1.16b
    aese v2.16b, v10.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v10.16b
    aesmc v3.16b, v3.16b
    aese v0.16b, v11.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v11.16b
    aesmc v1.16b, v1.16b
    aese v2.16b, v11.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v11.16b
    aesmc v3.16b, v3.16b
    aese v0.16b, v12.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v12.16b
    aesmc v1.16b, v1.16b
    aese v2.16b, v12.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v12.16b
    aesmc v3.16b, v3.16b
    aese v0.16b, v13.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v13.16b
    aesmc v1.16b, v1.16b
    aese v2.16b, v13.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v13.16b
    aesmc v3.16b, v3.16b
    aese v0.16b, v14.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v14.16b
    aesmc v1.16b, v1.16b
    aese v2.16b, v14.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v14.16b
    aesmc v3.16b, v3.16b
    aese v0.16b, v15.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v15.16b
    aesmc v1.16b, v1.16b
    aese v2.16b, v15.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v15.16b
    aesmc v3.16b, v3.16b
    aese v0.16b, v16.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v16.16b
    aesmc v1.16b, v1.16b
    aese v2.16b, v16.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v16.16b
    aesmc v3.16b, v3.16b
    aese v0.16b, v17.16b
    aese v1.16b, v17.16b
    aese v2.16b, v17.16b
    aese v3.16b, v17.16b
    ldp q4, q5, [x23]
    ldp q6, q7, [x23, #32]
    add x23, x23, #64
    eor v0.16b, v0.16b, v18.16b
    eor v1.16b, v1.16b, v18.16b
    eor v2.16b, v2.16b, v18.16b
    eor v3.16b, v3.16b, v18.16b
    eor v0.16b, v0.16b, v4.16b
    eor v1.16b, v1.16b, v5.16b
    eor v2.16b, v2.16b, v6.16b
    eor v3.16b, v3.16b, v7.16b
    stp q0, q1, [x25]
    stp q2, q3, [x25, #32]
    add x25, x25, #64
    sub x24, x24, #64
    cbnz x26, 10f
    mov v25.16b, v0.16b
    mov v26.16b, v1.16b
    mov v27.16b, v2.16b
    mov v28.16b, v3.16b
    b .Lgcm128_8blk_loop
10: mov v25.16b, v4.16b
    mov v26.16b, v5.16b
    mov v27.16b, v6.16b
    mov v28.16b, v7.16b

// --- HOT 8-BLOCK (128B) STITCHED LOOP: 1 SINGLE GHASH REDUCTION PER 128 BYTES! ---
.p2align 4
.Lgcm128_8blk_loop:
    cmp x24, #128
    b.lo .Lgcm128_8blk_epi
    ldp q4, q5, [x14, #0]
    ldp q6, q7, [x14, #32]
    rev32 v0.16b, v19.16b
    add v1.4s, v19.4s, v4.4s
    add v2.4s, v19.4s, v5.4s
    add v3.4s, v19.4s, v6.4s
    add v19.4s, v19.4s, v7.4s
    rev32 v1.16b, v1.16b
    rev32 v2.16b, v2.16b
    rev32 v3.16b, v3.16b
    add w27, w27, #4
    rev64 v25.16b, v25.16b
    ext   v25.16b, v25.16b, v25.16b, #8
    aese v0.16b, v8.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v8.16b
    aesmc v1.16b, v1.16b
    eor   v25.16b, v25.16b, v24.16b
    rev64 v26.16b, v26.16b
    ldp q23, q29, [x15, #0]
    aese v2.16b, v8.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v8.16b
    aesmc v3.16b, v3.16b
    ext   v26.16b, v26.16b, v26.16b, #8
    rev64 v27.16b, v27.16b
    aese v0.16b, v9.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v9.16b
    aesmc v1.16b, v1.16b
    ext   v27.16b, v27.16b, v27.16b, #8
    pmull  v20.1q, v25.1d, v23.1d
    pmull2 v21.1q, v25.2d, v23.2d
    aese v2.16b, v9.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v9.16b
    aesmc v3.16b, v3.16b
    rev64 v28.16b, v28.16b
    ext   v28.16b, v28.16b, v28.16b, #8
    pmull  v4.1q,  v26.1d, v29.1d
    pmull2 v5.1q,  v26.2d, v29.2d
    ldp q23, q29, [x15, #32]
    aese v0.16b, v10.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v10.16b
    aesmc v1.16b, v1.16b
    eor v20.16b, v20.16b, v4.16b
    eor v21.16b, v21.16b, v5.16b
    aese v2.16b, v10.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v10.16b
    aesmc v3.16b, v3.16b
    pmull  v4.1q,  v27.1d, v23.1d
    pmull2 v5.1q,  v27.2d, v23.2d
    aese v0.16b, v11.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v11.16b
    aesmc v1.16b, v1.16b
    eor v20.16b, v20.16b, v4.16b
    eor v21.16b, v21.16b, v5.16b
    aese v2.16b, v11.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v11.16b
    aesmc v3.16b, v3.16b
    pmull  v4.1q,  v28.1d, v29.1d
    pmull2 v5.1q,  v28.2d, v29.2d
    aese v0.16b, v12.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v12.16b
    aesmc v1.16b, v1.16b
    eor v20.16b, v20.16b, v4.16b
    eor v21.16b, v21.16b, v5.16b
    aese v2.16b, v12.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v12.16b
    aesmc v3.16b, v3.16b
    ext v4.16b, v25.16b, v25.16b, #8
    eor v25.16b, v25.16b, v4.16b
    ext v5.16b, v26.16b, v26.16b, #8
    eor v26.16b, v26.16b, v5.16b
    ldp q23, q29, [x15, #128]
    aese v0.16b, v13.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v13.16b
    aesmc v1.16b, v1.16b
    trn1 v25.2d, v25.2d, v26.2d
    ext v4.16b, v27.16b, v27.16b, #8
    eor v27.16b, v27.16b, v4.16b
    aese v2.16b, v13.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v13.16b
    aesmc v3.16b, v3.16b
    ext v5.16b, v28.16b, v28.16b, #8
    eor v28.16b, v28.16b, v5.16b
    trn1 v27.2d, v27.2d, v28.2d
    pmull  v4.1q, v25.1d, v23.1d
    pmull2 v5.1q, v25.2d, v23.2d
    aese v0.16b, v14.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v14.16b
    aesmc v1.16b, v1.16b
    pmull  v6.1q, v27.1d, v29.1d
    pmull2 v7.1q, v27.2d, v29.2d
    aese v2.16b, v14.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v14.16b
    aesmc v3.16b, v3.16b
    eor v22.16b, v4.16b, v5.16b
    eor v6.16b,  v6.16b, v7.16b
    eor v22.16b, v22.16b, v6.16b
    aese v0.16b, v15.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v15.16b
    aesmc v1.16b, v1.16b
    aese v2.16b, v15.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v15.16b
    aesmc v3.16b, v3.16b
    aese v0.16b, v16.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v16.16b
    aesmc v1.16b, v1.16b
    aese v2.16b, v16.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v16.16b
    aesmc v3.16b, v3.16b
    aese v0.16b, v17.16b
    aese v1.16b, v17.16b
    aese v2.16b, v17.16b
    aese v3.16b, v17.16b
    ldp q4, q5, [x23]
    ldp q6, q7, [x23, #32]
    add x23, x23, #64
    eor v0.16b, v0.16b, v18.16b
    eor v1.16b, v1.16b, v18.16b
    eor v2.16b, v2.16b, v18.16b
    eor v3.16b, v3.16b, v18.16b
    eor v0.16b, v0.16b, v4.16b
    eor v1.16b, v1.16b, v5.16b
    eor v2.16b, v2.16b, v6.16b
    eor v3.16b, v3.16b, v7.16b
    stp q0, q1, [x25]
    stp q2, q3, [x25, #32]
    add x25, x25, #64
    sub x24, x24, #64
    cbnz x26, 11f
    mov v25.16b, v0.16b
    mov v26.16b, v1.16b
    mov v27.16b, v2.16b
    mov v28.16b, v3.16b
    b 12f
11: mov v25.16b, v4.16b
    mov v26.16b, v5.16b
    mov v27.16b, v6.16b
    mov v28.16b, v7.16b
12:
    ldp q4, q5, [x14, #0]
    ldp q6, q7, [x14, #32]
    rev32 v0.16b, v19.16b
    add v1.4s, v19.4s, v4.4s
    add v2.4s, v19.4s, v5.4s
    add v3.4s, v19.4s, v6.4s
    add v19.4s, v19.4s, v7.4s
    rev32 v1.16b, v1.16b
    rev32 v2.16b, v2.16b
    rev32 v3.16b, v3.16b
    add w27, w27, #4
    rev64 v25.16b, v25.16b
    ext   v25.16b, v25.16b, v25.16b, #8
    aese v0.16b, v8.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v8.16b
    aesmc v1.16b, v1.16b
    rev64 v26.16b, v26.16b
    ldp q23, q29, [x15, #64]
    aese v2.16b, v8.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v8.16b
    aesmc v3.16b, v3.16b
    ext   v26.16b, v26.16b, v26.16b, #8
    rev64 v27.16b, v27.16b
    aese v0.16b, v9.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v9.16b
    aesmc v1.16b, v1.16b
    ext   v27.16b, v27.16b, v27.16b, #8
    pmull  v4.1q,  v25.1d, v23.1d
    pmull2 v5.1q,  v25.2d, v23.2d
    eor v20.16b, v20.16b, v4.16b
    eor v21.16b, v21.16b, v5.16b
    aese v2.16b, v9.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v9.16b
    aesmc v3.16b, v3.16b
    rev64 v28.16b, v28.16b
    ext   v28.16b, v28.16b, v28.16b, #8
    pmull  v4.1q,  v26.1d, v29.1d
    pmull2 v5.1q,  v26.2d, v29.2d
    ldp q23, q29, [x15, #96]
    aese v0.16b, v10.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v10.16b
    aesmc v1.16b, v1.16b
    eor v20.16b, v20.16b, v4.16b
    eor v21.16b, v21.16b, v5.16b
    aese v2.16b, v10.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v10.16b
    aesmc v3.16b, v3.16b
    pmull  v4.1q,  v27.1d, v23.1d
    pmull2 v5.1q,  v27.2d, v23.2d
    aese v0.16b, v11.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v11.16b
    aesmc v1.16b, v1.16b
    eor v20.16b, v20.16b, v4.16b
    eor v21.16b, v21.16b, v5.16b
    aese v2.16b, v11.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v11.16b
    aesmc v3.16b, v3.16b
    pmull  v4.1q,  v28.1d, v29.1d
    pmull2 v5.1q,  v28.2d, v29.2d
    aese v0.16b, v12.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v12.16b
    aesmc v1.16b, v1.16b
    eor v20.16b, v20.16b, v4.16b
    eor v21.16b, v21.16b, v5.16b
    aese v2.16b, v12.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v12.16b
    aesmc v3.16b, v3.16b
    ext v4.16b, v25.16b, v25.16b, #8
    eor v25.16b, v25.16b, v4.16b
    ext v5.16b, v26.16b, v26.16b, #8
    eor v26.16b, v26.16b, v5.16b
    ldp q23, q29, [x15, #160]
    aese v0.16b, v13.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v13.16b
    aesmc v1.16b, v1.16b
    trn1 v25.2d, v25.2d, v26.2d
    ext v4.16b, v27.16b, v27.16b, #8
    eor v27.16b, v27.16b, v4.16b
    aese v2.16b, v13.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v13.16b
    aesmc v3.16b, v3.16b
    ext v5.16b, v28.16b, v28.16b, #8
    eor v28.16b, v28.16b, v5.16b
    trn1 v27.2d, v27.2d, v28.2d
    pmull  v4.1q, v25.1d, v23.1d
    pmull2 v5.1q, v25.2d, v23.2d
    aese v0.16b, v14.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v14.16b
    aesmc v1.16b, v1.16b
    pmull  v6.1q, v27.1d, v29.1d
    pmull2 v7.1q, v27.2d, v29.2d
    aese v2.16b, v14.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v14.16b
    aesmc v3.16b, v3.16b
    eor v4.16b,  v4.16b, v5.16b
    eor v6.16b,  v6.16b, v7.16b
    aese v0.16b, v15.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v15.16b
    aesmc v1.16b, v1.16b
    eor v22.16b, v22.16b, v4.16b
    eor v22.16b, v22.16b, v6.16b
    eor v22.16b, v22.16b, v20.16b
    eor v22.16b, v22.16b, v21.16b
    movi v7.16b, #0
    aese v2.16b, v15.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v15.16b
    aesmc v3.16b, v3.16b
    ext v4.16b, v7.16b, v22.16b, #8
    ext v5.16b, v22.16b, v7.16b, #8
    eor v20.16b, v20.16b, v4.16b
    eor v21.16b, v21.16b, v5.16b
    pmull v6.1q, v20.1d, v31.1d
    ext   v20.16b, v20.16b, v20.16b, #8
    aese v0.16b, v16.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v16.16b
    aesmc v1.16b, v1.16b
    eor   v20.16b, v20.16b, v6.16b
    pmull v6.1q, v20.1d, v31.1d
    aese v2.16b, v16.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v16.16b
    aesmc v3.16b, v3.16b
    ext   v20.16b, v20.16b, v20.16b, #8
    aese v0.16b, v17.16b
    aese v1.16b, v17.16b
    eor   v20.16b, v20.16b, v6.16b
    aese v2.16b, v17.16b
    aese v3.16b, v17.16b
    eor   v24.16b, v20.16b, v21.16b
    ldp q4, q5, [x23]
    ldp q6, q7, [x23, #32]
    add x23, x23, #64
    eor v0.16b, v0.16b, v18.16b
    eor v1.16b, v1.16b, v18.16b
    eor v2.16b, v2.16b, v18.16b
    eor v3.16b, v3.16b, v18.16b
    eor v0.16b, v0.16b, v4.16b
    eor v1.16b, v1.16b, v5.16b
    eor v2.16b, v2.16b, v6.16b
    eor v3.16b, v3.16b, v7.16b
    stp q0, q1, [x25]
    stp q2, q3, [x25, #32]
    add x25, x25, #64
    sub x24, x24, #64
    cbnz x26, 13f
    mov v25.16b, v0.16b
    mov v26.16b, v1.16b
    mov v27.16b, v2.16b
    mov v28.16b, v3.16b
    b .Lgcm128_8blk_loop
13: mov v25.16b, v4.16b
    mov v26.16b, v5.16b
    mov v27.16b, v6.16b
    mov v28.16b, v7.16b
    b .Lgcm128_8blk_loop

.Lgcm128_8blk_epi:
    // Finish GHASH on final buffered 4 CT blocks in v25..v28 using H4..H1 at [x15 + 64..112]!
    rev64 v25.16b, v25.16b
    ext   v25.16b, v25.16b, v25.16b, #8
    eor   v25.16b, v25.16b, v24.16b
    rev64 v26.16b, v26.16b
    ext   v26.16b, v26.16b, v26.16b, #8
    rev64 v27.16b, v27.16b
    ext   v27.16b, v27.16b, v27.16b, #8
    rev64 v28.16b, v28.16b
    ext   v28.16b, v28.16b, v28.16b, #8
    ldp q23, q29, [x15, #64]
    pmull  v20.1q, v25.1d, v23.1d
    pmull2 v21.1q, v25.2d, v23.2d
    pmull  v4.1q,  v26.1d, v29.1d
    pmull2 v5.1q,  v26.2d, v29.2d
    eor v20.16b, v20.16b, v4.16b
    eor v21.16b, v21.16b, v5.16b
    ldp q23, q29, [x15, #96]
    pmull  v4.1q,  v27.1d, v23.1d
    pmull2 v5.1q,  v27.2d, v23.2d
    eor v20.16b, v20.16b, v4.16b
    eor v21.16b, v21.16b, v5.16b
    pmull  v4.1q,  v28.1d, v29.1d
    pmull2 v5.1q,  v28.2d, v29.2d
    eor v20.16b, v20.16b, v4.16b
    eor v21.16b, v21.16b, v5.16b
    ext v4.16b, v25.16b, v25.16b, #8
    eor v25.16b, v25.16b, v4.16b
    ext v5.16b, v26.16b, v26.16b, #8
    eor v26.16b, v26.16b, v5.16b
    trn1 v25.2d, v25.2d, v26.2d
    ext v4.16b, v27.16b, v27.16b, #8
    eor v27.16b, v27.16b, v4.16b
    ext v5.16b, v28.16b, v28.16b, #8
    eor v28.16b, v28.16b, v5.16b
    trn1 v27.2d, v27.2d, v28.2d
    ldp q23, q29, [x15, #160]
    pmull  v4.1q, v25.1d, v23.1d
    pmull2 v5.1q, v25.2d, v23.2d
    pmull  v6.1q, v27.1d, v29.1d
    pmull2 v7.1q, v27.2d, v29.2d
    eor v4.16b, v4.16b, v5.16b
    eor v6.16b, v6.16b, v7.16b
    eor v22.16b, v4.16b, v6.16b
    eor v22.16b, v22.16b, v20.16b
    eor v22.16b, v22.16b, v21.16b
    movi v7.16b, #0
    ext v4.16b, v7.16b, v22.16b, #8
    ext v5.16b, v22.16b, v7.16b, #8
    eor v20.16b, v20.16b, v4.16b
    eor v21.16b, v21.16b, v5.16b
    pmull v6.1q, v20.1d, v31.1d
    ext   v20.16b, v20.16b, v20.16b, #8
    eor   v20.16b, v20.16b, v6.16b
    pmull v6.1q, v20.1d, v31.1d
    ext   v20.16b, v20.16b, v20.16b, #8
    eor   v20.16b, v20.16b, v6.16b
    eor   v24.16b, v20.16b, v21.16b

    // Save updated g_acc back to [sp_orig+400] = [sp+656] and restore d8..d15!
    str q24, [sp, #656]
    movi v7.16b, #0
    stp q7, q7, [sp, #64]
    stp q7, q7, [sp, #96]
    stp q7, q7, [sp, #128]
    stp q7, q7, [sp, #160]
    stp q7, q7, [sp, #192]
    stp q7, q7, [sp, #224]
    ldp d8,  d9,  [sp, #0]
    ldp d10, d11, [sp, #16]
    ldp d12, d13, [sp, #32]
    ldp d14, d15, [sp, #48]
    add sp, sp, #256
    // Handle any remaining 64B block via .Lgcm_4blk_gen!

.Lgcm_4blk_gen:
    ldr q20, [sp, #336]
    ldr q21, [sp, #352]
    ldr q22, [sp, #368]
    ldr q23, [sp, #384]
    ldr q24, [sp, #400]
.Lgcm_4blk:
    cmp x24, #64
    b.lo .Lgcm_1blk
    ldr q0, [sp, #304]
    mov v1.16b, v0.16b
    mov v2.16b, v0.16b
    mov v3.16b, v0.16b
    rev w9, w27
    add w10, w27, #1
    rev w10, w10
    add w11, w27, #2
    rev w11, w11
    add w12, w27, #3
    rev w12, w12
    add w27, w27, #4
    ins v0.s[3], w9
    ins v1.s[3], w10
    ins v2.s[3], w11
    ins v3.s[3], w12
    add x0, sp, #64
    mov x1, x28
    bl pe_aes_enc4
    ldp q16, q17, [x23]
    ldp q18, q19, [x23, #32]
    add x23, x23, #64
    eor v0.16b, v0.16b, v16.16b
    eor v1.16b, v1.16b, v17.16b
    eor v2.16b, v2.16b, v18.16b
    eor v3.16b, v3.16b, v19.16b
    stp q0, q1, [x25]
    stp q2, q3, [x25, #32]
    add x25, x25, #64
    cbnz x26, 1f
    mov v16.16b, v0.16b
    mov v17.16b, v1.16b
    mov v18.16b, v2.16b
    mov v19.16b, v3.16b
1:  rev64 v16.16b, v16.16b
    ext   v16.16b, v16.16b, v16.16b, #8
    eor   v16.16b, v16.16b, v24.16b
    rev64 v17.16b, v17.16b
    ext   v17.16b, v17.16b, v17.16b, #8
    rev64 v18.16b, v18.16b
    ext   v18.16b, v18.16b, v18.16b, #8
    rev64 v19.16b, v19.16b
    ext   v19.16b, v19.16b, v19.16b, #8
    pmull  v4.1q,  v16.1d, v23.1d
    pmull2 v5.1q,  v16.2d, v23.2d
    pmull  v6.1q,  v17.1d, v22.1d
    pmull2 v7.1q,  v17.2d, v22.2d
    eor v4.16b, v4.16b, v6.16b
    eor v5.16b, v5.16b, v7.16b
    pmull  v6.1q,  v18.1d, v21.1d
    pmull2 v7.1q,  v18.2d, v21.2d
    eor v4.16b, v4.16b, v6.16b
    eor v5.16b, v5.16b, v7.16b
    pmull  v6.1q,  v19.1d, v20.1d
    pmull2 v7.1q,  v19.2d, v20.2d
    eor v4.16b, v4.16b, v6.16b
    eor v5.16b, v5.16b, v7.16b
    ext v0.16b, v23.16b, v23.16b, #8
    pmull  v7.1q,  v16.1d, v0.1d
    pmull2 v6.1q,  v16.2d, v0.2d
    eor v7.16b, v7.16b, v6.16b
    ext v0.16b, v22.16b, v22.16b, #8
    pmull  v1.1q,  v17.1d, v0.1d
    pmull2 v6.1q,  v17.2d, v0.2d
    eor v7.16b, v7.16b, v1.16b
    eor v7.16b, v7.16b, v6.16b
    ext v0.16b, v21.16b, v21.16b, #8
    pmull  v1.1q,  v18.1d, v0.1d
    pmull2 v6.1q,  v18.2d, v0.2d
    eor v7.16b, v7.16b, v1.16b
    eor v7.16b, v7.16b, v6.16b
    ext v0.16b, v20.16b, v20.16b, #8
    pmull  v1.1q,  v19.1d, v0.1d
    pmull2 v6.1q,  v19.2d, v0.2d
    eor v7.16b, v7.16b, v1.16b
    eor v7.16b, v7.16b, v6.16b
    movi v6.16b, #0
    ext v0.16b, v6.16b, v7.16b, #8
    ext v7.16b, v7.16b, v6.16b, #8
    eor v4.16b, v4.16b, v0.16b
    eor v5.16b, v5.16b, v7.16b
    bl pe_ghash_reduce
    mov v24.16b, v4.16b
    sub x24, x24, #64
    b .Lgcm_4blk

.Lgcm_1blk:
    str q24, [sp, #400]
.Lgcm_1blk_loop:
    cmp x24, #16
    b.lo .Lgcm_rem
    ldr q0, [sp, #304]
    rev w9, w27
    add w27, w27, #1
    ins v0.s[3], w9
    add x0, sp, #64
    mov x1, x28
    bl pe_aes_enc1
    ldr q16, [x23], #16
    eor v0.16b, v0.16b, v16.16b
    str q0, [x25], #16
    cbz x26, 2f
    mov v0.16b, v16.16b
2:  rev64 v0.16b, v0.16b
    ext v0.16b, v0.16b, v0.16b, #8
    ldr q1, [sp, #400]
    eor v0.16b, v0.16b, v1.16b
    ldr q1, [sp, #336]
    bl pe_ghash_mul
    str q0, [sp, #400]
    sub x24, x24, #16
    b .Lgcm_1blk_loop

.Lgcm_rem:
    cbz x24, .Lgcm_fin
    ldr q0, [sp, #304]
    rev w9, w27
    ins v0.s[3], w9
    add x0, sp, #64
    mov x1, x28
    bl pe_aes_enc1
    str q0, [sp, #304]          // ks in sp+304
    add x0, sp, #416
    mov w1, #0
    mov x2, #16
    bl pe_memset
    add x9, sp, #304
    add x10, sp, #416
    mov x11, #0
3:  cmp x11, x24
    b.hs 4f
    ldrb w12, [x23, x11]
    ldrb w13, [x9, x11]
    eor w14, w12, w13
    strb w14, [x25, x11]
    cmp x26, #0
    csel w15, w12, w14, ne      // ct byte
    strb w15, [x10, x11]
    add x11, x11, #1
    b 3b
4:  ldr q0, [sp, #416]
    rev64 v0.16b, v0.16b
    ext v0.16b, v0.16b, v0.16b, #8
    ldr q1, [sp, #400]
    eor v0.16b, v0.16b, v1.16b
    ldr q1, [sp, #336]
    bl pe_ghash_mul
    str q0, [sp, #400]

.Lgcm_fin:
    // Length block: [aad_bits:64be || ct_bits:64be]
    ldr x9, [sp, #440]
    lsl x9, x9, #3
    rev x9, x9
    ldr x10, [sp, #456]
    lsl x10, x10, #3
    rev x10, x10
    stp x9, x10, [sp, #416]
    ldr q0, [sp, #416]
    rev64 v0.16b, v0.16b
    ext v0.16b, v0.16b, v0.16b, #8
    ldr q1, [sp, #400]
    eor v0.16b, v0.16b, v1.16b
    ldr q1, [sp, #336]
    bl pe_ghash_mul
    rev64 v0.16b, v0.16b
    ext v0.16b, v0.16b, v0.16b, #8
    ldr q1, [sp, #320]          // tag_mask
    eor v0.16b, v0.16b, v1.16b
    str q0, [sp, #416]

    ldr x10, [sp, #472]         // tag_ptr
    cbnz x26, .Lgcm_verify
    // Encrypt: store tag16
    str q0, [x10]
    ldr x0, [sp, #456]
    b .Lgcm_done

.Lgcm_verify:
    add x0, sp, #416
    mov x1, x10
    mov x2, #16
    bl pe_ct_memcmp
    cbz x0, 5f
    // Auth failed: zero plaintext & return -1!
    ldr x0, [sp, #464]
    mov w1, #0
    ldr x2, [sp, #456]
    bl pe_memset
    mov x0, #-1
    b .Lgcm_done
5:  ldr x0, [sp, #456]

.Lgcm_done:
    mov x23, x0
    add x0, sp, #64
    mov w1, #0
    mov x2, #368
    bl pe_memset
    mov x0, x23
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #512
    ret

// ============================================================================
// 3. Hardware AES-CBC (pe_aes_cbc: x0=key, x1=is256, x2=iv16, x3=in, x4=out, x5=len, x6=is_dec)
// ============================================================================
pe_aes_cbc:
    stp x29, x30, [sp, #-320]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x23, x2                 // iv
    mov x24, x3                 // in
    mov x25, x4                 // out
    mov x26, x5                 // len
    mov x27, x6                 // is_dec
    mov x9, #10
    mov x10, #14
    cmp x1, #0
    csel x28, x10, x9, ne       // rounds
    mov x2, x1
    add x1, sp, #64
    bl pe_aes_keyexp
    ldr q16, [x23]              // prev = iv
    cbnz x27, .Lcbc_dec

.Lcbc_enc:
    cmp x26, #16
    b.lo .Lcbc_done
    ldr q0, [x24], #16
    eor v0.16b, v0.16b, v16.16b
    add x0, sp, #64
    mov x1, x28
    bl pe_aes_enc1
    str q0, [x25], #16
    mov v16.16b, v0.16b
    sub x26, x26, #16
    b .Lcbc_enc

.Lcbc_dec:
    cmp x26, #16
    b.lo .Lcbc_done
    ldr q17, [x24], #16         // ct
    mov v0.16b, v17.16b
    // AES decrypt using ARMv8 aesd/aesimc!
    add x2, sp, #64
    add x3, x2, x28, lsl #4     // &rk[rounds]
    ldr q1, [x3]
    aesd v0.16b, v1.16b
    aesimc v0.16b, v0.16b
    sub x4, x28, #1
1:  sub x3, x3, #16
    ldr q1, [x3]
    aesimc v1.16b, v1.16b
    aesd v0.16b, v1.16b
    subs x4, x4, #1
    b.eq 2f
    aesimc v0.16b, v0.16b
    b 1b
2:  ldr q1, [x2]                // rk[0]
    eor v0.16b, v0.16b, v1.16b
    eor v0.16b, v0.16b, v16.16b
    str q0, [x25], #16
    mov v16.16b, v17.16b
    sub x26, x26, #16
    b .Lcbc_dec

.Lcbc_done:
    str q16, [x23]
    add x0, sp, #64
    mov w1, #0
    mov x2, #240
    bl pe_memset
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #320
    ret

// ============================================================================
// 4. NEON 4-Block ChaCha20 + 64-bit Poly1305 (RFC 8439)
// ============================================================================
// pe_chacha20_block(x0=key32, w1=ctr, x2=nonce12, x3=out64)
pe_chacha20_block:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    // Build initial state at [sp+16..79], working state at [sp+80..143]
    adr x9, .Lcc_const
    ldp q0, q1, [x0]
    ldr q2, [x9]
    str q2, [sp, #16]
    stp q0, q1, [sp, #32]
    str w1, [sp, #64]
    ldr x10, [x2, #0]
    ldr w11, [x2, #8]
    str x10, [sp, #68]
    str w11, [sp, #76]
    ldp q0, q1, [sp, #16]
    ldp q2, q3, [sp, #48]
    // Use NEON row-vector ChaCha20 (4 columns in parallel in v0,v1,v2,v3!)
    // v0=row0, v1=row1, v2=row2, v3=row3 -> 10 double-rounds!
    mov v4.16b, v0.16b
    mov v5.16b, v1.16b
    mov v6.16b, v2.16b
    mov v7.16b, v3.16b
    mov x12, #10
1:  // Column round (4 columns in parallel!)
    add v0.4s, v0.4s, v1.4s
    eor v3.16b, v3.16b, v0.16b
    rev32 v3.8h, v3.8h
    add v2.4s, v2.4s, v3.4s
    eor v1.16b, v1.16b, v2.16b
    shl v8.4s, v1.4s, #12
    usra v8.4s, v1.4s, #20
    mov v1.16b, v8.16b
    add v0.4s, v0.4s, v1.4s
    eor v3.16b, v3.16b, v0.16b
    shl v8.4s, v3.4s, #8
    usra v8.4s, v3.4s, #24
    mov v3.16b, v8.16b
    add v2.4s, v2.4s, v3.4s
    eor v1.16b, v1.16b, v2.16b
    shl v8.4s, v1.4s, #7
    usra v8.4s, v1.4s, #25
    mov v1.16b, v8.16b
    // Diagonalize rows: v1<<<1, v2<<<2, v3<<<3 (byte ext by 4, 8, 12)
    ext v1.16b, v1.16b, v1.16b, #4
    ext v2.16b, v2.16b, v2.16b, #8
    ext v3.16b, v3.16b, v3.16b, #12
    // Diagonal round
    add v0.4s, v0.4s, v1.4s
    eor v3.16b, v3.16b, v0.16b
    rev32 v3.8h, v3.8h
    add v2.4s, v2.4s, v3.4s
    eor v1.16b, v1.16b, v2.16b
    shl v8.4s, v1.4s, #12
    usra v8.4s, v1.4s, #20
    mov v1.16b, v8.16b
    add v0.4s, v0.4s, v1.4s
    eor v3.16b, v3.16b, v0.16b
    shl v8.4s, v3.4s, #8
    usra v8.4s, v3.4s, #24
    mov v3.16b, v8.16b
    add v2.4s, v2.4s, v3.4s
    eor v1.16b, v1.16b, v2.16b
    shl v8.4s, v1.4s, #7
    usra v8.4s, v1.4s, #25
    mov v1.16b, v8.16b
    // Un-diagonalize rows: v1<<<3 (12), v2<<<2 (8), v3<<<1 (4)
    ext v1.16b, v1.16b, v1.16b, #12
    ext v2.16b, v2.16b, v2.16b, #8
    ext v3.16b, v3.16b, v3.16b, #4
    subs x12, x12, #1
    b.ne 1b

    add v0.4s, v0.4s, v4.4s
    add v1.4s, v1.4s, v5.4s
    add v2.4s, v2.4s, v6.4s
    add v3.4s, v3.4s, v7.4s
    stp q0, q1, [x3]
    stp q2, q3, [x3, #32]
    movi v4.16b, #0
    stp q4, q4, [sp, #16]
    stp q4, q4, [sp, #48]
    ldp x29, x30, [sp], #144
    ret

.p2align 4
.Lcc_const:
    .long 0x61707865, 0x3320646e, 0x79622d32, 0x6b206574

// 4-Block (256B) Interleaved NEON ChaCha20 XOR (v0..v15, 1-cycle TBL rotl8, 0 stack buffer!)
.p2align 4
.Lcc_rotl8:
    .byte 3,0,1,2, 7,4,5,6, 11,8,9,10, 15,12,13,14
.Lcc_c1234:
    .long 1,0,0,0, 2,0,0,0, 3,0,0,0, 4,0,0,0

// pe_chacha20_xor(x0=key32, w1=ctr, x2=nonce12, x3=in, x4=out, x5=len)
pe_chacha20_xor:
    stp x29, x30, [sp, #-208]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    stp d8,  d9,  [sp, #64]
    stp d10, d11, [sp, #80]
    stp d12, d13, [sp, #96]
    stp d14, d15, [sp, #112]
    // [sp+128..191]: 64B temp for tail < 256B
    mov x23, x0                 // key
    mov w24, w1                 // ctr
    mov x25, x2                 // nonce
    mov x26, x3                 // in
    mov x27, x4                 // out
    mov x28, x5                 // rem

    cmp x28, #256
    b.lo .Lcc_tail64

    // Load constant + key + initial row3 into v16..v19!
    adr x9, .Lcc_const
    ldr q16, [x9]               // row0 = "expand 32-byte k"
    ldp q17, q18, [x23]         // row1, row2 = key32
    str w24, [sp, #128]
    ldr x10, [x25, #0]
    ldr w11, [x25, #8]
    str x10, [sp, #132]
    str w11, [sp, #140]
    ldr q19, [sp, #128]         // row3 = {ctr, n0, n1, n2}
    adr x9, .Lcc_rotl8
    ldr q30, [x9]               // TBL rotl8 mask
    adr x9, .Lcc_c1234
    ldp q20, q21, [x9, #0]      // {1,0,0,0}, {2,0,0,0}
    ldp q22, q23, [x9, #32]     // {3,0,0,0}, {4,0,0,0}

.p2align 4
.Lcc_256_loop:
    cmp x28, #256
    b.lo .Lcc_tail64
    // Initialize 4 blocks in v0..v15 (row3 = ctr, ctr+1, ctr+2, ctr+3)
    mov v0.16b,  v16.16b
    mov v1.16b,  v17.16b
    mov v2.16b,  v18.16b
    mov v3.16b,  v19.16b
    mov v4.16b,  v16.16b
    mov v5.16b,  v17.16b
    mov v6.16b,  v18.16b
    add v7.4s,   v19.4s, v20.4s
    mov v8.16b,  v16.16b
    mov v9.16b,  v17.16b
    mov v10.16b, v18.16b
    add v11.4s,  v19.4s, v21.4s
    mov v12.16b, v16.16b
    mov v13.16b, v17.16b
    mov v14.16b, v18.16b
    add v15.4s,  v19.4s, v22.4s

    mov x12, #10
.Lcc_256_rnd:
    // a += b; d ^= a; d <<<= 16
    add v0.4s,  v0.4s,  v1.4s
    add v4.4s,  v4.4s,  v5.4s
    add v8.4s,  v8.4s,  v9.4s
    add v12.4s, v12.4s, v13.4s
    eor v3.16b,  v3.16b,  v0.16b
    eor v7.16b,  v7.16b,  v4.16b
    eor v11.16b, v11.16b, v8.16b
    eor v15.16b, v15.16b, v12.16b
    rev32 v3.8h,  v3.8h
    rev32 v7.8h,  v7.8h
    rev32 v11.8h, v11.8h
    rev32 v15.8h, v15.8h
    // c += d; b ^= c; b <<<= 12
    add v2.4s,  v2.4s,  v3.4s
    add v6.4s,  v6.4s,  v7.4s
    add v10.4s, v10.4s, v11.4s
    add v14.4s, v14.4s, v15.4s
    eor v1.16b,  v1.16b,  v2.16b
    eor v5.16b,  v5.16b,  v6.16b
    eor v9.16b,  v9.16b,  v10.16b
    eor v13.16b, v13.16b, v14.16b
    shl  v24.4s, v1.4s,  #12
    shl  v25.4s, v5.4s,  #12
    shl  v26.4s, v9.4s,  #12
    shl  v27.4s, v13.4s, #12
    usra v24.4s, v1.4s,  #20
    usra v25.4s, v5.4s,  #20
    usra v26.4s, v9.4s,  #20
    usra v27.4s, v13.4s, #20
    // a += b; d ^= a; d <<<= 8 (1-cycle TBL!)
    add v0.4s,  v0.4s,  v24.4s
    add v4.4s,  v4.4s,  v25.4s
    add v8.4s,  v8.4s,  v26.4s
    add v12.4s, v12.4s, v27.4s
    eor v3.16b,  v3.16b,  v0.16b
    eor v7.16b,  v7.16b,  v4.16b
    eor v11.16b, v11.16b, v8.16b
    eor v15.16b, v15.16b, v12.16b
    tbl v3.16b,  {v3.16b},  v30.16b
    tbl v7.16b,  {v7.16b},  v30.16b
    tbl v11.16b, {v11.16b}, v30.16b
    tbl v15.16b, {v15.16b}, v30.16b
    // c += d; b ^= c; b <<<= 7
    add v2.4s,  v2.4s,  v3.4s
    add v6.4s,  v6.4s,  v7.4s
    add v10.4s, v10.4s, v11.4s
    add v14.4s, v14.4s, v15.4s
    eor v24.16b, v24.16b, v2.16b
    eor v25.16b, v25.16b, v6.16b
    eor v26.16b, v26.16b, v10.16b
    eor v27.16b, v27.16b, v14.16b
    shl  v1.4s,  v24.4s, #7
    shl  v5.4s,  v25.4s, #7
    shl  v9.4s,  v26.4s, #7
    shl  v13.4s, v27.4s, #7
    usra v1.4s,  v24.4s, #25
    usra v5.4s,  v25.4s, #25
    usra v9.4s,  v26.4s, #25
    usra v13.4s, v27.4s, #25
    // Diagonalize all 4 blocks!
    ext v1.16b,  v1.16b,  v1.16b,  #4
    ext v5.16b,  v5.16b,  v5.16b,  #4
    ext v9.16b,  v9.16b,  v9.16b,  #4
    ext v13.16b, v13.16b, v13.16b, #4
    ext v2.16b,  v2.16b,  v2.16b,  #8
    ext v6.16b,  v6.16b,  v6.16b,  #8
    ext v10.16b, v10.16b, v10.16b, #8
    ext v14.16b, v14.16b, v14.16b, #8
    ext v3.16b,  v3.16b,  v3.16b,  #12
    ext v7.16b,  v7.16b,  v7.16b,  #12
    ext v11.16b, v11.16b, v11.16b, #12
    ext v15.16b, v15.16b, v15.16b, #12
    // a += b; d ^= a; d <<<= 16
    add v0.4s,  v0.4s,  v1.4s
    add v4.4s,  v4.4s,  v5.4s
    add v8.4s,  v8.4s,  v9.4s
    add v12.4s, v12.4s, v13.4s
    eor v3.16b,  v3.16b,  v0.16b
    eor v7.16b,  v7.16b,  v4.16b
    eor v11.16b, v11.16b, v8.16b
    eor v15.16b, v15.16b, v12.16b
    rev32 v3.8h,  v3.8h
    rev32 v7.8h,  v7.8h
    rev32 v11.8h, v11.8h
    rev32 v15.8h, v15.8h
    // c += d; b ^= c; b <<<= 12
    add v2.4s,  v2.4s,  v3.4s
    add v6.4s,  v6.4s,  v7.4s
    add v10.4s, v10.4s, v11.4s
    add v14.4s, v14.4s, v15.4s
    eor v1.16b,  v1.16b,  v2.16b
    eor v5.16b,  v5.16b,  v6.16b
    eor v9.16b,  v9.16b,  v10.16b
    eor v13.16b, v13.16b, v14.16b
    shl  v24.4s, v1.4s,  #12
    shl  v25.4s, v5.4s,  #12
    shl  v26.4s, v9.4s,  #12
    shl  v27.4s, v13.4s, #12
    usra v24.4s, v1.4s,  #20
    usra v25.4s, v5.4s,  #20
    usra v26.4s, v9.4s,  #20
    usra v27.4s, v13.4s, #20
    // a += b; d ^= a; d <<<= 8 (1-cycle TBL!)
    add v0.4s,  v0.4s,  v24.4s
    add v4.4s,  v4.4s,  v25.4s
    add v8.4s,  v8.4s,  v26.4s
    add v12.4s, v12.4s, v27.4s
    eor v3.16b,  v3.16b,  v0.16b
    eor v7.16b,  v7.16b,  v4.16b
    eor v11.16b, v11.16b, v8.16b
    eor v15.16b, v15.16b, v12.16b
    tbl v3.16b,  {v3.16b},  v30.16b
    tbl v7.16b,  {v7.16b},  v30.16b
    tbl v11.16b, {v11.16b}, v30.16b
    tbl v15.16b, {v15.16b}, v30.16b
    // c += d; b ^= c; b <<<= 7
    add v2.4s,  v2.4s,  v3.4s
    add v6.4s,  v6.4s,  v7.4s
    add v10.4s, v10.4s, v11.4s
    add v14.4s, v14.4s, v15.4s
    eor v24.16b, v24.16b, v2.16b
    eor v25.16b, v25.16b, v6.16b
    eor v26.16b, v26.16b, v10.16b
    eor v27.16b, v27.16b, v14.16b
    shl  v1.4s,  v24.4s, #7
    shl  v5.4s,  v25.4s, #7
    shl  v9.4s,  v26.4s, #7
    shl  v13.4s, v27.4s, #7
    usra v1.4s,  v24.4s, #25
    usra v5.4s,  v25.4s, #25
    usra v9.4s,  v26.4s, #25
    usra v13.4s, v27.4s, #25
    // Un-diagonalize all 4 blocks!
    ext v1.16b,  v1.16b,  v1.16b,  #12
    ext v5.16b,  v5.16b,  v5.16b,  #12
    ext v9.16b,  v9.16b,  v9.16b,  #12
    ext v13.16b, v13.16b, v13.16b, #12
    ext v2.16b,  v2.16b,  v2.16b,  #8
    ext v6.16b,  v6.16b,  v6.16b,  #8
    ext v10.16b, v10.16b, v10.16b, #8
    ext v14.16b, v14.16b, v14.16b, #8
    ext v3.16b,  v3.16b,  v3.16b,  #4
    ext v7.16b,  v7.16b,  v7.16b,  #4
    ext v11.16b, v11.16b, v11.16b, #4
    ext v15.16b, v15.16b, v15.16b, #4
    subs x12, x12, #1
    b.ne .Lcc_256_rnd

    // Feedforward initial state & direct XOR with [in] -> [out] (256 bytes!)
    // Block 0 (v0..v3)
    add v0.4s, v0.4s, v16.4s
    add v1.4s, v1.4s, v17.4s
    add v2.4s, v2.4s, v18.4s
    add v3.4s, v3.4s, v19.4s
    ldp q24, q25, [x26, #0]
    ldp q26, q27, [x26, #32]
    eor v0.16b, v0.16b, v24.16b
    eor v1.16b, v1.16b, v25.16b
    eor v2.16b, v2.16b, v26.16b
    eor v3.16b, v3.16b, v27.16b
    stp q0, q1, [x27, #0]
    stp q2, q3, [x27, #32]

    // Block 1 (v4..v7)
    add v28.4s, v19.4s, v20.4s
    add v4.4s, v4.4s, v16.4s
    add v5.4s, v5.4s, v17.4s
    add v6.4s, v6.4s, v18.4s
    add v7.4s, v7.4s, v28.4s
    ldp q24, q25, [x26, #64]
    ldp q26, q27, [x26, #96]
    eor v4.16b, v4.16b, v24.16b
    eor v5.16b, v5.16b, v25.16b
    eor v6.16b, v6.16b, v26.16b
    eor v7.16b, v7.16b, v27.16b
    stp q4, q5, [x27, #64]
    stp q6, q7, [x27, #96]

    // Block 2 (v8..v11)
    add v28.4s, v19.4s, v21.4s
    add v8.4s,  v8.4s,  v16.4s
    add v9.4s,  v9.4s,  v17.4s
    add v10.4s, v10.4s, v18.4s
    add v11.4s, v11.4s, v28.4s
    ldp q24, q25, [x26, #128]
    ldp q26, q27, [x26, #160]
    eor v8.16b,  v8.16b,  v24.16b
    eor v9.16b,  v9.16b,  v25.16b
    eor v10.16b, v10.16b, v26.16b
    eor v11.16b, v11.16b, v27.16b
    stp q8,  q9,  [x27, #128]
    stp q10, q11, [x27, #160]

    // Block 3 (v12..v15)
    add v28.4s, v19.4s, v22.4s
    add v12.4s, v12.4s, v16.4s
    add v13.4s, v13.4s, v17.4s
    add v14.4s, v14.4s, v18.4s
    add v15.4s, v15.4s, v28.4s
    ldp q24, q25, [x26, #192]
    ldp q26, q27, [x26, #224]
    eor v12.16b, v12.16b, v24.16b
    eor v13.16b, v13.16b, v25.16b
    eor v14.16b, v14.16b, v26.16b
    eor v15.16b, v15.16b, v27.16b
    stp q12, q13, [x27, #192]
    stp q14, q15, [x27, #224]

    add v19.4s, v19.4s, v23.4s
    add w24, w24, #4
    add x26, x26, #256
    add x27, x27, #256
    sub x28, x28, #256
    b .Lcc_256_loop

.Lcc_tail64:
    cbz x28, 9f
    mov x0, x23
    mov w1, w24
    mov x2, x25
    add x3, sp, #128
    bl pe_chacha20_block
    add w24, w24, #1
    cmp x28, #64
    b.lo 2f
    ldp q0, q1, [x26]
    ldp q2, q3, [x26, #32]
    ldp q4, q5, [sp, #128]
    ldp q6, q7, [sp, #160]
    eor v0.16b, v0.16b, v4.16b
    eor v1.16b, v1.16b, v5.16b
    eor v2.16b, v2.16b, v6.16b
    eor v3.16b, v3.16b, v7.16b
    stp q0, q1, [x27]
    stp q2, q3, [x27, #32]
    add x26, x26, #64
    add x27, x27, #64
    sub x28, x28, #64
    b .Lcc_tail64
2:  add x9, sp, #128
    mov x10, #0
3:  cmp x10, x28
    b.hs 9f
    ldrb w11, [x26, x10]
    ldrb w12, [x9, x10]
    eor w11, w11, w12
    strb w11, [x27, x10]
    add x10, x10, #1
    b 3b
9:  movi v4.16b, #0
    stp q4, q4, [sp, #128]
    stp q4, q4, [sp, #160]
    ldp d14, d15, [sp, #112]
    ldp d12, d13, [sp, #96]
    ldp d10, d11, [sp, #80]
    ldp d8,  d9,  [sp, #64]
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #208
    ret

// Poly1305 (64-bit mul/umulh mod 2^130 - 5!)
// State layout (64 bytes): [0]=r0, [8]=r1, [16]=h0, [24]=h1, [32]=h2, [40]=pad0, [48]=pad1
// pe_poly_init(x0=st64, x1=key32)
pe_poly_init:
    ldp x2, x3, [x1]
    mov x4, #0xffff
    movk x4, #0x0fff, lsl #16
    movk x4, #0xfffc, lsl #32
    movk x4, #0x0fff, lsl #48
    and x2, x2, x4              // r0 &= 0x0ffffffc0fffffff
    mov x4, #0xfffc
    movk x4, #0x0fff, lsl #16
    movk x4, #0xfffc, lsl #32
    movk x4, #0x0fff, lsl #48
    and x3, x3, x4              // r1 &= 0x0ffffffc0ffffffc
    stp x2, x3, [x0, #0]
    stp xzr, xzr, [x0, #16]
    str xzr, [x0, #32]
    ldp x4, x5, [x1, #16]
    stp x4, x5, [x0, #40]
    ret

// pe_poly_block(x0=st64, x1=t0, x2=t1, x3=hibit) — exact 130-bit mul/umulh mod 2^130-5!
pe_poly_block:
    ldp x4, x5, [x0, #0]        // r0, r1
    ldp x6, x7, [x0, #16]       // h0, h1
    ldr x8, [x0, #32]           // h2
    adds x6, x6, x1
    adcs x7, x7, x2
    adc  x8, x8, x3
    // d0 = h0*r0 + h1*(5*r1_4) where r1_4 = (r1 >> 2) * 5 -> wait: r1 is multiple of 4!
    // Exact 64-bit Poly1305: s1 = r1 + (r1 >> 2) = (5/4)*r1!
    // Since 2^128 ≡ 4 * 2^126 ≡ 5/4 (mod 2^130 - 5), exact formula:
    //   d0 = h0*r0 + h1*s1  (where s1 = r1 + (r1 >> 2) fits in 62 bits!)
    //   d1 = h0*r1 + h1*r0 + h2*s1
    //   d2 = h2*r0
    // Wait: let's verify: (h0 + h1*2^64 + h2*2^128)*(r0 + r1*2^64)
    // = h0*r0 + (h0*r1 + h1*r0)*2^64 + (h1*r1 + h2*r0)*2^128 + h2*r1*2^192
    // Since 2^130 ≡ 5 -> 2^128 * (4*k) ≡ 5*k, and r1 is divisible by 4 (r1 = 4*k):
    //   h1*r1*2^128 ≡ h1*(5*r1/4) = h1*s1 (EXACT!)
    //   h2*r1*2^192 = h2*r1*2^128*2^64 ≡ h2*s1*2^64 (EXACT!)
    add x9, x5, x5, lsr #2      // s1 = r1 + (r1 >> 2) = (5/4)*r1
    // d0_lo/hi = h0*r0 + h1*s1
    mul   x10, x6, x4
    umulh x11, x6, x4
    mul   x12, x7, x9
    umulh x13, x7, x9
    adds  x10, x10, x12         // d0_lo
    adc   x11, x11, x13         // d0_hi
    // d1_lo/hi = h0*r1 + h1*r0 + h2*s1 + d0_hi
    mul   x12, x6, x5
    umulh x13, x6, x5
    adds  x11, x11, x12
    adc   x13, x13, xzr
    mul   x12, x7, x4
    umulh x14, x7, x4
    adds  x11, x11, x12
    adcs  x13, x13, x14
    adc   x15, xzr, xzr         // d1_carry2
    mul   x12, x8, x9
    umulh x14, x8, x9
    adds  x11, x11, x12         // d1_lo
    adcs  x13, x13, x14
    adc   x15, x15, xzr
    // d2 = h2*r0 + d1_hi (x13)  (h2 <= 5, r0 < 2^60 -> h2*r0 < 2^63, no overflow!)
    mul   x12, x8, x4
    adds  x13, x13, x12         // d2 (can carry into bit 64? h2<=5, d1_hi<2^62 -> never overflows!)
    // Now state = x10 + x11*2^64 + x13*2^128; reduce top bits of x13 (bits >= 2) via *5
    and   x8, x13, #3           // new h2 = x13 & 3
    lsr   x14, x13, #2          // q = x13 >> 2
    add   x14, x14, x14, lsl #2 // 5 * q
    adds  x6, x10, x14
    adcs  x7, x11, xzr
    adc   x8, x8, xzr
    stp x6, x7, [x0, #16]
    str x8, [x0, #32]
    ret

// pe_poly_update_padded(x0=st64, x1=data, x2=len) — 100% inline register-resident loop!
pe_poly_update_padded:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    str x25, [sp, #32]
    mov x23, x0
    mov x24, x1
    mov x25, x2

    // Keep r0, r1, s1, h0, h1, h2 in registers across the entire buffer!
    ldp x4, x5, [x23, #0]       // r0, r1
    add x9, x5, x5, lsr #2      // s1 = r1 + (r1 >> 2)
    ldp x6, x7, [x23, #16]      // h0, h1
    ldr x8, [x23, #32]          // h2
    mov x3, #1

.p2align 4
1:  cmp x25, #16
    b.lo 2f
    ldp x1, x2, [x24], #16
    adds x6, x6, x1
    adcs x7, x7, x2
    adc  x8, x8, x3
    mul   x10, x6, x4
    umulh x11, x6, x4
    mul   x12, x7, x9
    umulh x13, x7, x9
    adds  x10, x10, x12
    adc   x11, x11, x13
    mul   x12, x6, x5
    umulh x13, x6, x5
    adds  x11, x11, x12
    adc   x13, x13, xzr
    mul   x12, x7, x4
    umulh x14, x7, x4
    adds  x11, x11, x12
    adcs  x13, x13, x14
    adc   x15, xzr, xzr
    mul   x12, x8, x9
    umulh x14, x8, x9
    adds  x11, x11, x12
    adcs  x13, x13, x14
    adc   x15, x15, xzr
    mul   x12, x8, x4
    adds  x13, x13, x12
    and   x8,  x13, #3
    lsr   x14, x13, #2
    add   x14, x14, x14, lsl #2
    adds  x6,  x10, x14
    adcs  x7,  x11, xzr
    adc   x8,  x8,  xzr
    sub   x25, x25, #16
    b 1b

2:  stp x6, x7, [x23, #16]
    str x8, [x23, #32]
    cbz x25, 9f
    sub sp, sp, #16
    stp xzr, xzr, [sp]
    mov x0, sp
    mov x1, x24
    mov x2, x25
    bl pe_memcpy
    ldp x1, x2, [sp]
    add sp, sp, #16
    mov x0, x23
    mov x3, #1
    bl pe_poly_block
9:  ldr x25, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// pe_poly_final(x0=st64, x1=tag16)
pe_poly_final:
    ldp x2, x3, [x0, #16]       // h0, h1
    ldr x4, [x0, #32]           // h2
    // Full reduction mod 2^130 - 5
    lsr x5, x4, #2
    and x4, x4, #3
    add x5, x5, x5, lsl #2
    adds x2, x2, x5
    adcs x3, x3, xzr
    adc  x4, x4, xzr
    // Compute g = h + 5 - 2^130; if g >= 0 (no borrow), select g
    adds x5, x2, #5
    adcs x6, x3, xzr
    adc  x7, x4, xzr
    lsr  x8, x7, #2             // 1 if h + 5 >= 2^130
    cmp  x8, #0
    csel x2, x5, x2, ne
    csel x3, x6, x3, ne
    // Add pad0, pad1 mod 2^128
    ldp x9, x10, [x0, #40]
    adds x2, x2, x9
    adc  x3, x3, x10
    stp x2, x3, [x1]
    ret

// ============================================================================
// STITCHED Transposed 4-Block NEON ChaCha20 (0 ext!) + Scalar Poly1305!
// Runs ChaCha20 on NEON pipes and Poly1305 on Integer ALU/MUL pipes IN PARALLEL!
// pe_chacha_poly_stitch_enc(x0=key32, x1=nonce12, x2=in, x3=out, x4=len, x5=poly_st64)
// ============================================================================
.p2align 4
.Lcc_t_lanes:
    .long 0, 1, 2, 3
    .long 4, 4, 4, 4

pe_chacha_poly_stitch_enc:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x21, x22, [sp, #16]
    stp x23, x24, [sp, #32]
    stp x25, x26, [sp, #48]
    stp x27, x28, [sp, #64]
    stp d8,  d9,  [sp, #80]
    stp d10, d11, [sp, #96]
    stp d12, d13, [sp, #112]
    stp d14, d15, [sp, #128]

    mov x23, x0                 // key32
    mov x24, x1                 // nonce12
    mov x26, x2                 // in
    mov x27, x3                 // out
    mov x28, x4                 // rem
    mov x25, x5                 // poly_st64

    // Setup ChaCha20 initial rows v16..v19, counters v22={1,2,3,4}, v21={4,4,4,4}, v30=rotl8!
    adr x9, .Lcc_const
    ldr q16, [x9]
    ldp q17, q18, [x23]
    mov w21, #1                 // ctr = 1
    sub sp, sp, #16
    str w21, [sp, #0]
    ldr x10, [x24, #0]
    ldr w11, [x24, #8]
    str x10, [sp, #4]
    str w11, [sp, #12]
    ldr q19, [sp, #0]
    add sp, sp, #16
    adr x9, .Lcc_t_lanes
    ldp q20, q21, [x9]          // q20={0,1,2,3}, q21={4,4,4,4}
    dup v22.4s, w21             // {1,1,1,1}
    add v22.4s, v22.4s, v20.4s  // {1,2,3,4}
    adr x9, .Lcc_rotl8
    ldr q30, [x9]

    // Load Poly1305 state into scalar registers! (ZERO memory spills across entire 64 KiB!)
    ldp x4, x5, [x25, #0]       // r0, r1
    add x9, x5, x5, lsr #2      // s1 = r1 + (r1 >> 2)
    ldp x6, x7, [x25, #16]      // h0, h1
    ldr x8, [x25, #32]          // h2
    mov x3, #1                  // hibit = 1

    // --- PROLOGUE: Encrypt first 256 bytes (NO Poly1305 yet) ---
    mov x0, x27                 // poly_ptr = out (will authenticate this 256B during next iter!)
    dup v0.4s,  v16.s[0]
    dup v1.4s,  v16.s[1]
    dup v2.4s,  v16.s[2]
    dup v3.4s,  v16.s[3]
    dup v4.4s,  v17.s[0]
    dup v5.4s,  v17.s[1]
    dup v6.4s,  v17.s[2]
    dup v7.4s,  v17.s[3]
    dup v8.4s,  v18.s[0]
    dup v9.4s,  v18.s[1]
    dup v10.4s, v18.s[2]
    dup v11.4s, v18.s[3]
    mov v12.16b, v22.16b
    dup v13.4s, v19.s[1]
    dup v14.4s, v19.s[2]
    dup v15.4s, v19.s[3]
    mov x16, #10
.Lcp_pro_rnd:
    add v0.4s, v0.4s, v4.4s
    add v1.4s, v1.4s, v5.4s
    add v2.4s, v2.4s, v6.4s
    add v3.4s, v3.4s, v7.4s
    eor v12.16b, v12.16b, v0.16b
    eor v13.16b, v13.16b, v1.16b
    eor v14.16b, v14.16b, v2.16b
    eor v15.16b, v15.16b, v3.16b
    rev32 v12.8h, v12.8h
    rev32 v13.8h, v13.8h
    rev32 v14.8h, v14.8h
    rev32 v15.8h, v15.8h
    add v8.4s, v8.4s, v12.4s
    add v9.4s, v9.4s, v13.4s
    add v10.4s, v10.4s, v14.4s
    add v11.4s, v11.4s, v15.4s
    eor v4.16b, v4.16b, v8.16b
    eor v5.16b, v5.16b, v9.16b
    eor v6.16b, v6.16b, v10.16b
    eor v7.16b, v7.16b, v11.16b
    shl v24.4s, v4.4s, #12
    shl v25.4s, v5.4s, #12
    shl v26.4s, v6.4s, #12
    shl v27.4s, v7.4s, #12
    usra v24.4s, v4.4s, #20
    usra v25.4s, v5.4s, #20
    usra v26.4s, v6.4s, #20
    usra v27.4s, v7.4s, #20
    add v0.4s, v0.4s, v24.4s
    add v1.4s, v1.4s, v25.4s
    add v2.4s, v2.4s, v26.4s
    add v3.4s, v3.4s, v27.4s
    eor v12.16b, v12.16b, v0.16b
    eor v13.16b, v13.16b, v1.16b
    eor v14.16b, v14.16b, v2.16b
    eor v15.16b, v15.16b, v3.16b
    tbl v12.16b, {v12.16b}, v30.16b
    tbl v13.16b, {v13.16b}, v30.16b
    tbl v14.16b, {v14.16b}, v30.16b
    tbl v15.16b, {v15.16b}, v30.16b
    add v8.4s, v8.4s, v12.4s
    add v9.4s, v9.4s, v13.4s
    add v10.4s, v10.4s, v14.4s
    add v11.4s, v11.4s, v15.4s
    eor v24.16b, v24.16b, v8.16b
    eor v25.16b, v25.16b, v9.16b
    eor v26.16b, v26.16b, v10.16b
    eor v27.16b, v27.16b, v11.16b
    shl v4.4s, v24.4s, #7
    shl v5.4s, v25.4s, #7
    shl v6.4s, v26.4s, #7
    shl v7.4s, v27.4s, #7
    usra v4.4s, v24.4s, #25
    usra v5.4s, v25.4s, #25
    usra v6.4s, v26.4s, #25
    usra v7.4s, v27.4s, #25
    add v0.4s, v0.4s, v5.4s
    add v1.4s, v1.4s, v6.4s
    add v2.4s, v2.4s, v7.4s
    add v3.4s, v3.4s, v4.4s
    eor v15.16b, v15.16b, v0.16b
    eor v12.16b, v12.16b, v1.16b
    eor v13.16b, v13.16b, v2.16b
    eor v14.16b, v14.16b, v3.16b
    rev32 v15.8h, v15.8h
    rev32 v12.8h, v12.8h
    rev32 v13.8h, v13.8h
    rev32 v14.8h, v14.8h
    add v10.4s, v10.4s, v15.4s
    add v11.4s, v11.4s, v12.4s
    add v8.4s, v8.4s, v13.4s
    add v9.4s, v9.4s, v14.4s
    eor v5.16b, v5.16b, v10.16b
    eor v6.16b, v6.16b, v11.16b
    eor v7.16b, v7.16b, v8.16b
    eor v4.16b, v4.16b, v9.16b
    shl v24.4s, v5.4s, #12
    shl v25.4s, v6.4s, #12
    shl v26.4s, v7.4s, #12
    shl v27.4s, v4.4s, #12
    usra v24.4s, v5.4s, #20
    usra v25.4s, v6.4s, #20
    usra v26.4s, v7.4s, #20
    usra v27.4s, v4.4s, #20
    add v0.4s, v0.4s, v24.4s
    add v1.4s, v1.4s, v25.4s
    add v2.4s, v2.4s, v26.4s
    add v3.4s, v3.4s, v27.4s
    eor v15.16b, v15.16b, v0.16b
    eor v12.16b, v12.16b, v1.16b
    eor v13.16b, v13.16b, v2.16b
    eor v14.16b, v14.16b, v3.16b
    tbl v15.16b, {v15.16b}, v30.16b
    tbl v12.16b, {v12.16b}, v30.16b
    tbl v13.16b, {v13.16b}, v30.16b
    tbl v14.16b, {v14.16b}, v30.16b
    add v10.4s, v10.4s, v15.4s
    add v11.4s, v11.4s, v12.4s
    add v8.4s, v8.4s, v13.4s
    add v9.4s, v9.4s, v14.4s
    eor v24.16b, v24.16b, v10.16b
    eor v25.16b, v25.16b, v11.16b
    eor v26.16b, v26.16b, v8.16b
    eor v27.16b, v27.16b, v9.16b
    shl v5.4s, v24.4s, #7
    shl v6.4s, v25.4s, #7
    shl v7.4s, v26.4s, #7
    shl v4.4s, v27.4s, #7
    usra v5.4s, v24.4s, #25
    usra v6.4s, v25.4s, #25
    usra v7.4s, v26.4s, #25
    usra v4.4s, v27.4s, #25
    subs x16, x16, #1
    b.ne .Lcp_pro_rnd
    trn1 v24.4s, v0.4s, v1.4s
    trn2 v25.4s, v0.4s, v1.4s
    trn1 v26.4s, v2.4s, v3.4s
    trn2 v27.4s, v2.4s, v3.4s
    trn1 v0.2d, v24.2d, v26.2d
    trn1 v1.2d, v25.2d, v27.2d
    trn2 v2.2d, v24.2d, v26.2d
    trn2 v3.2d, v25.2d, v27.2d
    add v0.4s, v0.4s, v16.4s
    add v1.4s, v1.4s, v16.4s
    add v2.4s, v2.4s, v16.4s
    add v3.4s, v3.4s, v16.4s
    ldr q24, [x26, #0]
    ldr q25, [x26, #64]
    ldr q26, [x26, #128]
    ldr q27, [x26, #192]
    eor v0.16b, v0.16b, v24.16b
    eor v1.16b, v1.16b, v25.16b
    eor v2.16b, v2.16b, v26.16b
    eor v3.16b, v3.16b, v27.16b
    str q0, [x27, #0]
    str q1, [x27, #64]
    str q2, [x27, #128]
    str q3, [x27, #192]
    trn1 v24.4s, v4.4s, v5.4s
    trn2 v25.4s, v4.4s, v5.4s
    trn1 v26.4s, v6.4s, v7.4s
    trn2 v27.4s, v6.4s, v7.4s
    trn1 v4.2d, v24.2d, v26.2d
    trn1 v5.2d, v25.2d, v27.2d
    trn2 v6.2d, v24.2d, v26.2d
    trn2 v7.2d, v25.2d, v27.2d
    add v4.4s, v4.4s, v17.4s
    add v5.4s, v5.4s, v17.4s
    add v6.4s, v6.4s, v17.4s
    add v7.4s, v7.4s, v17.4s
    ldr q24, [x26, #16]
    ldr q25, [x26, #80]
    ldr q26, [x26, #144]
    ldr q27, [x26, #208]
    eor v4.16b, v4.16b, v24.16b
    eor v5.16b, v5.16b, v25.16b
    eor v6.16b, v6.16b, v26.16b
    eor v7.16b, v7.16b, v27.16b
    str q4, [x27, #16]
    str q5, [x27, #80]
    str q6, [x27, #144]
    str q7, [x27, #208]
    trn1 v24.4s, v8.4s, v9.4s
    trn2 v25.4s, v8.4s, v9.4s
    trn1 v26.4s, v10.4s, v11.4s
    trn2 v27.4s, v10.4s, v11.4s
    trn1 v8.2d, v24.2d, v26.2d
    trn1 v9.2d, v25.2d, v27.2d
    trn2 v10.2d, v24.2d, v26.2d
    trn2 v11.2d, v25.2d, v27.2d
    add v8.4s, v8.4s, v18.4s
    add v9.4s, v9.4s, v18.4s
    add v10.4s, v10.4s, v18.4s
    add v11.4s, v11.4s, v18.4s
    ldr q24, [x26, #32]
    ldr q25, [x26, #96]
    ldr q26, [x26, #160]
    ldr q27, [x26, #224]
    eor v8.16b, v8.16b, v24.16b
    eor v9.16b, v9.16b, v25.16b
    eor v10.16b, v10.16b, v26.16b
    eor v11.16b, v11.16b, v27.16b
    str q8, [x27, #32]
    str q9, [x27, #96]
    str q10, [x27, #160]
    str q11, [x27, #224]
    dup v24.4s, v19.s[1]
    dup v25.4s, v19.s[2]
    dup v26.4s, v19.s[3]
    add v12.4s, v12.4s, v22.4s
    add v13.4s, v13.4s, v24.4s
    add v14.4s, v14.4s, v25.4s
    add v15.4s, v15.4s, v26.4s
    trn1 v24.4s, v12.4s, v13.4s
    trn2 v25.4s, v12.4s, v13.4s
    trn1 v26.4s, v14.4s, v15.4s
    trn2 v27.4s, v14.4s, v15.4s
    trn1 v12.2d, v24.2d, v26.2d
    trn1 v13.2d, v25.2d, v27.2d
    trn2 v14.2d, v24.2d, v26.2d
    trn2 v15.2d, v25.2d, v27.2d
    ldr q24, [x26, #48]
    ldr q25, [x26, #112]
    ldr q26, [x26, #176]
    ldr q27, [x26, #240]
    eor v12.16b, v12.16b, v24.16b
    eor v13.16b, v13.16b, v25.16b
    eor v14.16b, v14.16b, v26.16b
    eor v15.16b, v15.16b, v27.16b
    str q12, [x27, #48]
    str q13, [x27, #112]
    str q14, [x27, #176]
    str q15, [x27, #240]
    add v22.4s, v22.4s, v21.4s
    add w21, w21, #4
    add x26, x26, #256
    add x27, x27, #256
    sub x28, x28, #256

// --- MAIN STITCHED LOOP: Transposed 4-block ChaCha20 (NEON) || 16 blocks Poly1305 (Scalar)! ---
.p2align 4
.Lcp_stitch_loop:
    cmp x28, #256
    b.lo .Lcp_stitch_epilogue
    dup v0.4s,  v16.s[0]
    dup v1.4s,  v16.s[1]
    dup v2.4s,  v16.s[2]
    dup v3.4s,  v16.s[3]
    dup v4.4s,  v17.s[0]
    dup v5.4s,  v17.s[1]
    dup v6.4s,  v17.s[2]
    dup v7.4s,  v17.s[3]
    dup v8.4s,  v18.s[0]
    dup v9.4s,  v18.s[1]
    dup v10.4s, v18.s[2]
    dup v11.4s, v18.s[3]
    mov v12.16b, v22.16b
    dup v13.4s, v19.s[1]
    dup v14.4s, v19.s[2]
    dup v15.4s, v19.s[3]
    // 8 double-rounds interleaved with 2 Poly1305 blocks each = 16 Poly1305 blocks (256B)!
    mov x16, #8
.Lcp_st_rnd8:
    add v0.4s, v0.4s, v4.4s
    add v1.4s, v1.4s, v5.4s
    add v2.4s, v2.4s, v6.4s
    add v3.4s, v3.4s, v7.4s
    ldp x1, x2, [x0], #16
    adds x6, x6, x1
    adcs x7, x7, x2
    adc  x8, x8, x3
    mul   x10, x6, x4
    umulh x11, x6, x4
    mul   x12, x7, x9
    umulh x13, x7, x9
    eor v12.16b, v12.16b, v0.16b
    eor v13.16b, v13.16b, v1.16b
    eor v14.16b, v14.16b, v2.16b
    eor v15.16b, v15.16b, v3.16b
    rev32 v12.8h, v12.8h
    rev32 v13.8h, v13.8h
    rev32 v14.8h, v14.8h
    rev32 v15.8h, v15.8h
    add v8.4s, v8.4s, v12.4s
    add v9.4s, v9.4s, v13.4s
    add v10.4s, v10.4s, v14.4s
    add v11.4s, v11.4s, v15.4s
    adds  x10, x10, x12
    adc   x11, x11, x13
    mul   x12, x6, x5
    umulh x13, x6, x5
    adds  x11, x11, x12
    adc   x13, x13, xzr
    eor v4.16b, v4.16b, v8.16b
    eor v5.16b, v5.16b, v9.16b
    eor v6.16b, v6.16b, v10.16b
    eor v7.16b, v7.16b, v11.16b
    shl v24.4s, v4.4s, #12
    shl v25.4s, v5.4s, #12
    shl v26.4s, v6.4s, #12
    shl v27.4s, v7.4s, #12
    usra v24.4s, v4.4s, #20
    usra v25.4s, v5.4s, #20
    usra v26.4s, v6.4s, #20
    usra v27.4s, v7.4s, #20
    add v0.4s, v0.4s, v24.4s
    add v1.4s, v1.4s, v25.4s
    add v2.4s, v2.4s, v26.4s
    add v3.4s, v3.4s, v27.4s
    mul   x12, x7, x4
    umulh x14, x7, x4
    adds  x11, x11, x12
    adcs  x13, x13, x14
    adc   x15, xzr, xzr
    mul   x12, x8, x9
    umulh x14, x8, x9
    eor v12.16b, v12.16b, v0.16b
    eor v13.16b, v13.16b, v1.16b
    eor v14.16b, v14.16b, v2.16b
    eor v15.16b, v15.16b, v3.16b
    tbl v12.16b, {v12.16b}, v30.16b
    tbl v13.16b, {v13.16b}, v30.16b
    tbl v14.16b, {v14.16b}, v30.16b
    tbl v15.16b, {v15.16b}, v30.16b
    add v8.4s, v8.4s, v12.4s
    add v9.4s, v9.4s, v13.4s
    add v10.4s, v10.4s, v14.4s
    add v11.4s, v11.4s, v15.4s
    adds  x11, x11, x12
    adcs  x13, x13, x14
    mul   x12, x8, x4
    adds  x13, x13, x12
    and   x8,  x13, #3
    lsr   x14, x13, #2
    add   x14, x14, x14, lsl #2
    adds  x6,  x10, x14
    adcs  x7,  x11, xzr
    adc   x8,  x8,  xzr
    eor v24.16b, v24.16b, v8.16b
    eor v25.16b, v25.16b, v9.16b
    eor v26.16b, v26.16b, v10.16b
    eor v27.16b, v27.16b, v11.16b
    shl v4.4s, v24.4s, #7
    shl v5.4s, v25.4s, #7
    shl v6.4s, v26.4s, #7
    shl v7.4s, v27.4s, #7
    usra v4.4s, v24.4s, #25
    usra v5.4s, v25.4s, #25
    usra v6.4s, v26.4s, #25
    usra v7.4s, v27.4s, #25
    add v0.4s, v0.4s, v5.4s
    add v1.4s, v1.4s, v6.4s
    add v2.4s, v2.4s, v7.4s
    add v3.4s, v3.4s, v4.4s
    ldp x1, x2, [x0], #16
    adds x6, x6, x1
    adcs x7, x7, x2
    adc  x8, x8, x3
    mul   x10, x6, x4
    umulh x11, x6, x4
    mul   x12, x7, x9
    umulh x13, x7, x9
    eor v15.16b, v15.16b, v0.16b
    eor v12.16b, v12.16b, v1.16b
    eor v13.16b, v13.16b, v2.16b
    eor v14.16b, v14.16b, v3.16b
    rev32 v15.8h, v15.8h
    rev32 v12.8h, v12.8h
    rev32 v13.8h, v13.8h
    rev32 v14.8h, v14.8h
    add v10.4s, v10.4s, v15.4s
    add v11.4s, v11.4s, v12.4s
    add v8.4s, v8.4s, v13.4s
    add v9.4s, v9.4s, v14.4s
    adds  x10, x10, x12
    adc   x11, x11, x13
    mul   x12, x6, x5
    umulh x13, x6, x5
    adds  x11, x11, x12
    adc   x13, x13, xzr
    eor v5.16b, v5.16b, v10.16b
    eor v6.16b, v6.16b, v11.16b
    eor v7.16b, v7.16b, v8.16b
    eor v4.16b, v4.16b, v9.16b
    shl v24.4s, v5.4s, #12
    shl v25.4s, v6.4s, #12
    shl v26.4s, v7.4s, #12
    shl v27.4s, v4.4s, #12
    usra v24.4s, v5.4s, #20
    usra v25.4s, v6.4s, #20
    usra v26.4s, v7.4s, #20
    usra v27.4s, v4.4s, #20
    add v0.4s, v0.4s, v24.4s
    add v1.4s, v1.4s, v25.4s
    add v2.4s, v2.4s, v26.4s
    add v3.4s, v3.4s, v27.4s
    mul   x12, x7, x4
    umulh x14, x7, x4
    adds  x11, x11, x12
    adcs  x13, x13, x14
    adc   x15, xzr, xzr
    mul   x12, x8, x9
    umulh x14, x8, x9
    eor v15.16b, v15.16b, v0.16b
    eor v12.16b, v12.16b, v1.16b
    eor v13.16b, v13.16b, v2.16b
    eor v14.16b, v14.16b, v3.16b
    tbl v15.16b, {v15.16b}, v30.16b
    tbl v12.16b, {v12.16b}, v30.16b
    tbl v13.16b, {v13.16b}, v30.16b
    tbl v14.16b, {v14.16b}, v30.16b
    add v10.4s, v10.4s, v15.4s
    add v11.4s, v11.4s, v12.4s
    add v8.4s, v8.4s, v13.4s
    add v9.4s, v9.4s, v14.4s
    adds  x11, x11, x12
    adcs  x13, x13, x14
    mul   x12, x8, x4
    adds  x13, x13, x12
    and   x8,  x13, #3
    lsr   x14, x13, #2
    add   x14, x14, x14, lsl #2
    adds  x6,  x10, x14
    adcs  x7,  x11, xzr
    adc   x8,  x8,  xzr
    eor v24.16b, v24.16b, v10.16b
    eor v25.16b, v25.16b, v11.16b
    eor v26.16b, v26.16b, v8.16b
    eor v27.16b, v27.16b, v9.16b
    shl v5.4s, v24.4s, #7
    shl v6.4s, v25.4s, #7
    shl v7.4s, v26.4s, #7
    shl v4.4s, v27.4s, #7
    usra v5.4s, v24.4s, #25
    usra v6.4s, v25.4s, #25
    usra v7.4s, v26.4s, #25
    usra v4.4s, v27.4s, #25
    subs x16, x16, #1
    b.ne .Lcp_st_rnd8
    // Final 2 double-rounds (pure ChaCha20, Poly1305 for previous 256B is already 100% DONE!)
    mov x16, #2
.Lcp_st_rnd2:
    add v0.4s, v0.4s, v4.4s
    add v1.4s, v1.4s, v5.4s
    add v2.4s, v2.4s, v6.4s
    add v3.4s, v3.4s, v7.4s
    eor v12.16b, v12.16b, v0.16b
    eor v13.16b, v13.16b, v1.16b
    eor v14.16b, v14.16b, v2.16b
    eor v15.16b, v15.16b, v3.16b
    rev32 v12.8h, v12.8h
    rev32 v13.8h, v13.8h
    rev32 v14.8h, v14.8h
    rev32 v15.8h, v15.8h
    add v8.4s, v8.4s, v12.4s
    add v9.4s, v9.4s, v13.4s
    add v10.4s, v10.4s, v14.4s
    add v11.4s, v11.4s, v15.4s
    eor v4.16b, v4.16b, v8.16b
    eor v5.16b, v5.16b, v9.16b
    eor v6.16b, v6.16b, v10.16b
    eor v7.16b, v7.16b, v11.16b
    shl v24.4s, v4.4s, #12
    shl v25.4s, v5.4s, #12
    shl v26.4s, v6.4s, #12
    shl v27.4s, v7.4s, #12
    usra v24.4s, v4.4s, #20
    usra v25.4s, v5.4s, #20
    usra v26.4s, v6.4s, #20
    usra v27.4s, v7.4s, #20
    add v0.4s, v0.4s, v24.4s
    add v1.4s, v1.4s, v25.4s
    add v2.4s, v2.4s, v26.4s
    add v3.4s, v3.4s, v27.4s
    eor v12.16b, v12.16b, v0.16b
    eor v13.16b, v13.16b, v1.16b
    eor v14.16b, v14.16b, v2.16b
    eor v15.16b, v15.16b, v3.16b
    tbl v12.16b, {v12.16b}, v30.16b
    tbl v13.16b, {v13.16b}, v30.16b
    tbl v14.16b, {v14.16b}, v30.16b
    tbl v15.16b, {v15.16b}, v30.16b
    add v8.4s, v8.4s, v12.4s
    add v9.4s, v9.4s, v13.4s
    add v10.4s, v10.4s, v14.4s
    add v11.4s, v11.4s, v15.4s
    eor v24.16b, v24.16b, v8.16b
    eor v25.16b, v25.16b, v9.16b
    eor v26.16b, v26.16b, v10.16b
    eor v27.16b, v27.16b, v11.16b
    shl v4.4s, v24.4s, #7
    shl v5.4s, v25.4s, #7
    shl v6.4s, v26.4s, #7
    shl v7.4s, v27.4s, #7
    usra v4.4s, v24.4s, #25
    usra v5.4s, v25.4s, #25
    usra v6.4s, v26.4s, #25
    usra v7.4s, v27.4s, #25
    add v0.4s, v0.4s, v5.4s
    add v1.4s, v1.4s, v6.4s
    add v2.4s, v2.4s, v7.4s
    add v3.4s, v3.4s, v4.4s
    eor v15.16b, v15.16b, v0.16b
    eor v12.16b, v12.16b, v1.16b
    eor v13.16b, v13.16b, v2.16b
    eor v14.16b, v14.16b, v3.16b
    rev32 v15.8h, v15.8h
    rev32 v12.8h, v12.8h
    rev32 v13.8h, v13.8h
    rev32 v14.8h, v14.8h
    add v10.4s, v10.4s, v15.4s
    add v11.4s, v11.4s, v12.4s
    add v8.4s, v8.4s, v13.4s
    add v9.4s, v9.4s, v14.4s
    eor v5.16b, v5.16b, v10.16b
    eor v6.16b, v6.16b, v11.16b
    eor v7.16b, v7.16b, v8.16b
    eor v4.16b, v4.16b, v9.16b
    shl v24.4s, v5.4s, #12
    shl v25.4s, v6.4s, #12
    shl v26.4s, v7.4s, #12
    shl v27.4s, v4.4s, #12
    usra v24.4s, v5.4s, #20
    usra v25.4s, v6.4s, #20
    usra v26.4s, v7.4s, #20
    usra v27.4s, v4.4s, #20
    add v0.4s, v0.4s, v24.4s
    add v1.4s, v1.4s, v25.4s
    add v2.4s, v2.4s, v26.4s
    add v3.4s, v3.4s, v27.4s
    eor v15.16b, v15.16b, v0.16b
    eor v12.16b, v12.16b, v1.16b
    eor v13.16b, v13.16b, v2.16b
    eor v14.16b, v14.16b, v3.16b
    tbl v15.16b, {v15.16b}, v30.16b
    tbl v12.16b, {v12.16b}, v30.16b
    tbl v13.16b, {v13.16b}, v30.16b
    tbl v14.16b, {v14.16b}, v30.16b
    add v10.4s, v10.4s, v15.4s
    add v11.4s, v11.4s, v12.4s
    add v8.4s, v8.4s, v13.4s
    add v9.4s, v9.4s, v14.4s
    eor v24.16b, v24.16b, v10.16b
    eor v25.16b, v25.16b, v11.16b
    eor v26.16b, v26.16b, v8.16b
    eor v27.16b, v27.16b, v9.16b
    shl v5.4s, v24.4s, #7
    shl v6.4s, v25.4s, #7
    shl v7.4s, v26.4s, #7
    shl v4.4s, v27.4s, #7
    usra v5.4s, v24.4s, #25
    usra v6.4s, v25.4s, #25
    usra v7.4s, v26.4s, #25
    usra v4.4s, v27.4s, #25
    subs x16, x16, #1
    b.ne .Lcp_st_rnd2
    trn1 v24.4s, v0.4s, v1.4s
    trn2 v25.4s, v0.4s, v1.4s
    trn1 v26.4s, v2.4s, v3.4s
    trn2 v27.4s, v2.4s, v3.4s
    trn1 v0.2d, v24.2d, v26.2d
    trn1 v1.2d, v25.2d, v27.2d
    trn2 v2.2d, v24.2d, v26.2d
    trn2 v3.2d, v25.2d, v27.2d
    add v0.4s, v0.4s, v16.4s
    add v1.4s, v1.4s, v16.4s
    add v2.4s, v2.4s, v16.4s
    add v3.4s, v3.4s, v16.4s
    ldr q24, [x26, #0]
    ldr q25, [x26, #64]
    ldr q26, [x26, #128]
    ldr q27, [x26, #192]
    eor v0.16b, v0.16b, v24.16b
    eor v1.16b, v1.16b, v25.16b
    eor v2.16b, v2.16b, v26.16b
    eor v3.16b, v3.16b, v27.16b
    str q0, [x27, #0]
    str q1, [x27, #64]
    str q2, [x27, #128]
    str q3, [x27, #192]
    trn1 v24.4s, v4.4s, v5.4s
    trn2 v25.4s, v4.4s, v5.4s
    trn1 v26.4s, v6.4s, v7.4s
    trn2 v27.4s, v6.4s, v7.4s
    trn1 v4.2d, v24.2d, v26.2d
    trn1 v5.2d, v25.2d, v27.2d
    trn2 v6.2d, v24.2d, v26.2d
    trn2 v7.2d, v25.2d, v27.2d
    add v4.4s, v4.4s, v17.4s
    add v5.4s, v5.4s, v17.4s
    add v6.4s, v6.4s, v17.4s
    add v7.4s, v7.4s, v17.4s
    ldr q24, [x26, #16]
    ldr q25, [x26, #80]
    ldr q26, [x26, #144]
    ldr q27, [x26, #208]
    eor v4.16b, v4.16b, v24.16b
    eor v5.16b, v5.16b, v25.16b
    eor v6.16b, v6.16b, v26.16b
    eor v7.16b, v7.16b, v27.16b
    str q4, [x27, #16]
    str q5, [x27, #80]
    str q6, [x27, #144]
    str q7, [x27, #208]
    trn1 v24.4s, v8.4s, v9.4s
    trn2 v25.4s, v8.4s, v9.4s
    trn1 v26.4s, v10.4s, v11.4s
    trn2 v27.4s, v10.4s, v11.4s
    trn1 v8.2d, v24.2d, v26.2d
    trn1 v9.2d, v25.2d, v27.2d
    trn2 v10.2d, v24.2d, v26.2d
    trn2 v11.2d, v25.2d, v27.2d
    add v8.4s, v8.4s, v18.4s
    add v9.4s, v9.4s, v18.4s
    add v10.4s, v10.4s, v18.4s
    add v11.4s, v11.4s, v18.4s
    ldr q24, [x26, #32]
    ldr q25, [x26, #96]
    ldr q26, [x26, #160]
    ldr q27, [x26, #224]
    eor v8.16b, v8.16b, v24.16b
    eor v9.16b, v9.16b, v25.16b
    eor v10.16b, v10.16b, v26.16b
    eor v11.16b, v11.16b, v27.16b
    str q8, [x27, #32]
    str q9, [x27, #96]
    str q10, [x27, #160]
    str q11, [x27, #224]
    dup v24.4s, v19.s[1]
    dup v25.4s, v19.s[2]
    dup v26.4s, v19.s[3]
    add v12.4s, v12.4s, v22.4s
    add v13.4s, v13.4s, v24.4s
    add v14.4s, v14.4s, v25.4s
    add v15.4s, v15.4s, v26.4s
    trn1 v24.4s, v12.4s, v13.4s
    trn2 v25.4s, v12.4s, v13.4s
    trn1 v26.4s, v14.4s, v15.4s
    trn2 v27.4s, v14.4s, v15.4s
    trn1 v12.2d, v24.2d, v26.2d
    trn1 v13.2d, v25.2d, v27.2d
    trn2 v14.2d, v24.2d, v26.2d
    trn2 v15.2d, v25.2d, v27.2d
    ldr q24, [x26, #48]
    ldr q25, [x26, #112]
    ldr q26, [x26, #176]
    ldr q27, [x26, #240]
    eor v12.16b, v12.16b, v24.16b
    eor v13.16b, v13.16b, v25.16b
    eor v14.16b, v14.16b, v26.16b
    eor v15.16b, v15.16b, v27.16b
    str q12, [x27, #48]
    str q13, [x27, #112]
    str q14, [x27, #176]
    str q15, [x27, #240]
    add v22.4s, v22.4s, v21.4s
    add w21, w21, #4
    add x26, x26, #256
    add x27, x27, #256
    sub x28, x28, #256
    b .Lcp_stitch_loop

.Lcp_stitch_epilogue:
    // Save updated Poly1305 state, then authenticate final buffered 256B + handle <256B tail!
    stp x6, x7, [x25, #16]
    str x8, [x25, #32]
    // Authenticate remaining 256B at [x0]
    mov x1, x0
    mov x0, x25
    mov x2, #256
    bl pe_poly_update_padded
    cbz x28, .Lcp_st_done
    // Encrypt tail < 256B + Poly1305 tail
    mov x0, x23
    mov w1, w21
    mov x2, x24
    mov x3, x26
    mov x4, x27
    mov x5, x28
    bl pe_chacha20_xor
    mov x0, x25
    mov x1, x27
    mov x2, x28
    bl pe_poly_update_padded

.Lcp_st_done:
    ldp d14, d15, [sp, #128]
    ldp d12, d13, [sp, #112]
    ldp d10, d11, [sp, #96]
    ldp d8,  d9,  [sp, #80]
    ldp x27, x28, [sp, #64]
    ldp x25, x26, [sp, #48]
    ldp x23, x24, [sp, #32]
    ldp x21, x22, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// pe_chacha_poly_raw(x0=key32, x1=nonce12, x2=aad, x3=aad_len,
//                    [sp+0]=in, [sp+8]=in_len, [sp+16]=out, [sp+24]=tag16, [sp+32]=is_dec) -> x0=in_len or -1
pe_chacha_poly_raw:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..127]: poly_key64, [sp+128..191]: poly_st64, [sp+192..207]: computed_tag16
    mov x23, x0                 // key
    mov x24, x1                 // nonce
    mov x25, x2                 // aad
    mov x26, x3                 // aad_len

    // 1. OTK = ChaCha20(key, 0, nonce)[0..31]
    mov w1, #0
    mov x2, x24
    add x3, sp, #64
    bl pe_chacha20_block
    add x0, sp, #128
    add x1, sp, #64
    bl pe_poly_init

    // 2. Poly1305(AAD || pad16)
    add x0, sp, #128
    mov x1, x25
    mov x2, x26
    bl pe_poly_update_padded

    ldr x27, [x29, #224 + 32]   // is_dec
    ldr x28, [x29, #224 + 8]    // in_len
    cbnz x27, .Lcp_dec_path

    // Encrypt: stitched transposed 4-block ChaCha20 + Poly1305 when len >= 512!
    cmp x28, #512
    b.lo 10f
    mov x0, x23
    mov x1, x24
    ldr x2, [x29, #224 + 0]
    ldr x3, [x29, #224 + 16]
    mov x4, x28
    add x5, sp, #128
    bl pe_chacha_poly_stitch_enc
    b .Lcp_lens
10: mov x0, x23
    mov w1, #1
    mov x2, x24
    ldr x3, [x29, #224 + 0]
    ldr x4, [x29, #224 + 16]
    mov x5, x28
    bl pe_chacha20_xor
    add x0, sp, #128
    ldr x1, [x29, #224 + 16]
    mov x2, x28
    bl pe_poly_update_padded
    b .Lcp_lens

.Lcp_dec_path:
    // Decrypt: Poly1305(in) FIRST!
    add x0, sp, #128
    ldr x1, [x29, #224 + 0]
    mov x2, x28
    bl pe_poly_update_padded

.Lcp_lens:
    add x0, sp, #128
    mov x1, x26                 // aad_len
    mov x2, x28                 // ct_len
    mov x3, #1
    bl pe_poly_block
    add x0, sp, #128
    add x1, sp, #192
    bl pe_poly_final

    ldr x9, [x29, #224 + 24]    // tag_ptr
    cbnz x27, .Lcp_verify
    ldr q0, [sp, #192]
    str q0, [x9]
    mov x0, x28
    b .Lcp_done

.Lcp_verify:
    add x0, sp, #192
    mov x1, x9
    mov x2, #16
    bl pe_ct_memcmp
    cbz x0, 1f
    mov x0, #-1
    b .Lcp_done
1:  mov x0, x23
    mov w1, #1
    mov x2, x24
    ldr x3, [x29, #224 + 0]
    ldr x4, [x29, #224 + 16]
    mov x5, x28
    bl pe_chacha20_xor
    mov x0, x28

.Lcp_done:
    mov x23, x0
    add x0, sp, #64
    mov w1, #0
    mov x2, #144
    bl pe_memset
    mov x0, x23
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #224
    ret

// ============================================================================
// 5. RC4-128 (Opt-in legacy SSL 2.0 / SSL 3.0 / TLS 1.0)
// ============================================================================
// pe_rc4_init(x0=ctx260, x1=key, x2=klen)
pe_rc4_init:
    mov x3, #0
1:  strb w3, [x0, x3]
    add x3, x3, #1
    cmp x3, #256
    b.lo 1b
    mov x3, #0                  // i
    mov w4, #0                  // j
    mov x5, #0                  // ki
2:  ldrb w6, [x0, x3]
    ldrb w7, [x1, x5]
    add w4, w4, w6
    add w4, w4, w7
    and w4, w4, #255
    ldrb w8, [x0, x4]
    strb w8, [x0, x3]
    strb w6, [x0, x4]
    add x5, x5, #1
    cmp x5, x2
    csel x5, xzr, x5, hs
    add x3, x3, #1
    cmp x3, #256
    b.lo 2b
    strh wzr, [x0, #256]
    ret

// pe_rc4_crypt(x0=ctx260, x1=in, x2=out, x3=len)
pe_rc4_crypt:
    ldrb w4, [x0, #256]         // i
    ldrb w5, [x0, #257]         // j
    mov x6, #0
1:  cmp x6, x3
    b.hs 2f
    add w4, w4, #1
    and w4, w4, #255
    ldrb w7, [x0, x4]
    add w5, w5, w7
    and w5, w5, #255
    ldrb w8, [x0, x5]
    strb w8, [x0, x4]
    strb w7, [x0, x5]
    add w7, w7, w8
    and w7, w7, #255
    ldrb w9, [x0, x7]
    ldrb w10, [x1, x6]
    eor w10, w10, w9
    strb w10, [x2, x6]
    add x6, x6, #1
    b 1b
2:  strb w4, [x0, #256]
    strb w5, [x0, #257]
    ret

// ============================================================================
// Dispatch Handlers for Ops 7..12 (AEAD Encrypt / Decrypt)
// ============================================================================
// Args in x19:
//   [0]=key_ptr, [8]=key_len
//   [16]=nonce_ptr, [24]=nonce_len
//   [32]=aad_ptr, [40]=aad_len
//   [48]=in_ptr, [56]=in_len
//   [64]=out_ptr, [72]=out_cap
.Lpe_op_aes128_gcm_enc:
    bl pe_need_aes
    mov x23, #0                 // is256=0
    mov x24, #0                 // is_dec=0
    b .Lpe_gcm_common
.Lpe_op_aes128_gcm_dec:
    bl pe_need_aes
    mov x23, #0
    mov x24, #1
    b .Lpe_gcm_common
.Lpe_op_aes256_gcm_enc:
    bl pe_need_aes
    mov x23, #1
    mov x24, #0
    b .Lpe_gcm_common
.Lpe_op_aes256_gcm_dec:
    bl pe_need_aes
    mov x23, #1
    mov x24, #1

.Lpe_gcm_common:
    // Validate key_len (16 or 32), nonce_len == 12, out_cap
    ldr x9, [x19, #8]
    mov x10, #16
    mov x11, #32
    cmp x23, #0
    csel x10, x11, x10, ne
    cmp x9, x10
    b.ne .Lpe_ret_neg1
    ldr x9, [x19, #24]
    cmp x9, #12
    b.ne .Lpe_ret_neg1
    ldr x25, [x19, #56]         // in_len
    ldr x26, [x19, #72]         // out_cap
    ldr x27, [x19, #48]         // in_ptr
    ldr x28, [x19, #64]         // out_ptr
    cbnz x24, 1f
    // Encrypt: need out_cap >= in_len + 16; tag goes at out_ptr + in_len
    add x9, x25, #16
    cmp x26, x9
    b.lo .Lpe_ret_neg1
    add x10, x28, x25           // tag_ptr
    mov x11, x25                // crypt_len = in_len
    b 2f
1:  // Decrypt: need in_len >= 16 and out_cap >= in_len - 16; tag is at in_ptr + in_len - 16
    cmp x25, #16
    b.lo .Lpe_ret_neg1
    sub x11, x25, #16           // crypt_len = in_len - 16
    cmp x26, x11
    b.lo .Lpe_ret_neg1
    add x10, x27, x11           // tag_ptr
2:  sub sp, sp, #48
    str x27, [sp, #0]
    str x11, [sp, #8]
    str x28, [sp, #16]
    str x10, [sp, #24]
    str x24, [sp, #32]
    ldr x0, [x19, #0]           // key
    mov x1, x23                 // is256
    ldr x2, [x19, #16]          // iv12
    ldr x3, [x19, #32]          // aad
    ldr x4, [x19, #40]          // aad_len
    bl pe_aes_gcm_raw
    add sp, sp, #48
    cmp x0, #0
    b.lt .Lpe_ret
    cbnz x24, .Lpe_ret
    add x0, x0, #16             // encrypt returns ct_len + 16
    b .Lpe_ret

.Lpe_op_chacha_enc:
    mov x24, #0
    b .Lpe_chacha_common
.Lpe_op_chacha_dec:
    mov x24, #1
.Lpe_chacha_common:
    ldr x9, [x19, #8]
    cmp x9, #32
    b.ne .Lpe_ret_neg1
    ldr x9, [x19, #24]
    cmp x9, #12
    b.ne .Lpe_ret_neg1
    ldr x25, [x19, #56]
    ldr x26, [x19, #72]
    ldr x27, [x19, #48]
    ldr x28, [x19, #64]
    cbnz x24, 1f
    add x9, x25, #16
    cmp x26, x9
    b.lo .Lpe_ret_neg1
    add x10, x28, x25
    mov x11, x25
    b 2f
1:  cmp x25, #16
    b.lo .Lpe_ret_neg1
    sub x11, x25, #16
    cmp x26, x11
    b.lo .Lpe_ret_neg1
    add x10, x27, x11
2:  sub sp, sp, #48
    str x27, [sp, #0]
    str x11, [sp, #8]
    str x28, [sp, #16]
    str x10, [sp, #24]
    str x24, [sp, #32]
    ldr x0, [x19, #0]
    ldr x1, [x19, #16]
    ldr x2, [x19, #32]
    ldr x3, [x19, #40]
    bl pe_chacha_poly_raw
    add sp, sp, #48
    cmp x0, #0
    b.lt .Lpe_ret
    cbnz x24, .Lpe_ret
    add x0, x0, #16
    b .Lpe_ret
