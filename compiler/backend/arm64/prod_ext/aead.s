// compiler/backend/arm64/prod_ext/aead.s
// 100% Pure ARM64 Assembly:
//   - Hardware ARMv8 AES-128 & AES-256 (aese/aesmc/aesd/aesimc) + 4-block pipelined CTR + HW pmull/pmull2 GHASH!
//   - Hardware AES-CBC (for SSL 3.0 / TLS 1.0-1.2 / DTLS 1.0)
//   - 4-block NEON SIMD ChaCha20 + 64-bit Poly1305 (RFC 8439)
//   - RC4-128 (opt-in legacy SSL 2.0 / SSL 3.0 / TLS 1.0)

// ============================================================================
// 1. Hardware AES-128 & AES-256 Key Schedule (using ARMv8 `aese` for SubWord!)
// ============================================================================
.equ HWCAP_BIT_PMULL, 4

// pe_need_aes: called by extras.s AES ops while x21 and x22 still hold bss_ptr and os_flag.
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
    cmp x22, #3
    b.hs 2f
    mov x0, #2
    adr x1, .Laes_missing_text
    mov x2, #79
    mov x8, #64                 // write
    svc #0
    mov x0, #101
    mov x8, #94                 // exit_group
    svc #0
2:  brk #1
.Laes_missing_text:
    .ascii "error: this processor has no AES instructions, which AES and TLS need on ARM64\n"
.Laes_missing_end:
    .p2align 2

// pe_aes_keyexp(x0=key_ptr, x1=rk_out[240B], x2=is256) -> writes rk_out (clobbers x3..x11, v0..v2, v31)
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

// pe_aes_enc1(v0=block, x0=rk, x1=rounds(10 or 14)) -> v0=encrypted (clobbers x2, x3, v0..v2)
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

// pe_aes_enc4(v0..v3=4 blocks, x0=rk, x1=rounds) -> v0..v3=encrypted (clobbers x2, x3, v0..v5)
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

// pe_ghash_reduce(v4=lo128, v5=hi128) -> v4=reduced GF(2^128) product (clobbers x8, v4..v7, v30, v31)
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

// pe_ghash_mul(v0=a, v1=b) -> v0=a*b in GF(2^128) (clobbers v0, v3..v7, v30, v31, x8)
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
// pe_aes_gcm_cached(..., x5=ctx_ptr[640B] or 0): caches rk, H1..H4, and 8-block shifted H table (#538)
// Clobbers x0..x15, v0..v7, v16..v31 and upper v8..v15 (preserves x19..x28, d8..d15).
pe_aes_gcm_raw:
    mov x5, #0
pe_aes_gcm_cached:
    mov x11, x30
    add x8, x21, #PE_HWCAP
    bl pe_hwcap
    mov x30, x11
    tbz x9, #HWCAP_BIT_AES, 1f
    tbnz x9, #HWCAP_BIT_PMULL, 2f
1:  b pe_aes_gcm_sw
2:  sub sp, sp, #512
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
    //   [sp+496]:      ctx_ptr (or 0)
    mov x9, #10
    mov x10, #14
    cmp x1, #0
    csel x9, x10, x9, ne
    str x9,  [sp, #432]
    str x4,  [sp, #440]
    str x2,  [sp, #488]
    str x5,  [sp, #496]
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

    // Check key/GHASH cache in ctx_ptr (x5) (#538)
    cbz x5, .Lgcm_key_miss
    ldr x9, [x5, #336]          // valid_flags
    and x9, x9, #7              // bits 0..2: rk|H1..H4|is256
    mov x10, #3
    mov x11, #7
    cmp x1, #0
    csel x10, x11, x10, ne      // expected flags: 3 (AES-128) or 7 (AES-256)
    cmp x9, x10
    b.ne .Lgcm_key_miss
    ldp x9, x10, [x0, #0]
    ldp x11, x12, [x5, #304]
    eor x9, x9, x11
    eor x10, x10, x12
    orr x9, x9, x10
    cbnz x9, .Lgcm_key_miss
    cbz x1, .Lgcm_key_hit
    ldp x9, x10, [x0, #16]
    ldp x11, x12, [x5, #320]
    eor x9, x9, x11
    eor x10, x10, x12
    orr x9, x9, x10
    cbnz x9, .Lgcm_key_miss

.Lgcm_key_hit:
    // Fast copy cached rk[240B] -> [sp+64] and H1..H4[64B] -> [sp+336]
    ldp q0, q1, [x5, #0]
    stp q0, q1, [sp, #64]
    ldp q0, q1, [x5, #32]
    stp q0, q1, [sp, #96]
    ldp q0, q1, [x5, #64]
    stp q0, q1, [sp, #128]
    ldp q0, q1, [x5, #96]
    stp q0, q1, [sp, #160]
    ldp q0, q1, [x5, #128]
    stp q0, q1, [sp, #192]
    ldr q0,     [x5, #160]
    str q0,     [sp, #224]
    cbz x1, 1f
    ldp q0, q1, [x5, #176]
    stp q0, q1, [sp, #240]
    ldp q0, q1, [x5, #208]
    stp q0, q1, [sp, #272]
1:  ldp q0, q1, [x5, #240]
    stp q0, q1, [sp, #336]
    ldp q0, q1, [x5, #272]
    stp q0, q1, [sp, #368]
    b .Lgcm_key_ready

.Lgcm_key_miss:
    // Save raw key bytes in ctx if ctx_ptr != 0 before x0 is clobbered
    cbz x5, 2f
    ldp x9, x10, [x0, #0]
    stp x9, x10, [x5, #304]
    cbz x1, 2f
    ldp x9, x10, [x0, #16]
    stp x9, x10, [x5, #320]
2:  // 1. Expand AES key into [sp+64]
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

    // Populate cache if ctx_ptr != 0 (#538)
    ldr x5, [sp, #496]
    cbz x5, .Lgcm_key_ready
    ldp q0, q1, [sp, #64]
    stp q0, q1, [x5, #0]
    ldp q0, q1, [sp, #96]
    stp q0, q1, [x5, #32]
    ldp q0, q1, [sp, #128]
    stp q0, q1, [x5, #64]
    ldp q0, q1, [sp, #160]
    stp q0, q1, [x5, #96]
    ldp q0, q1, [sp, #192]
    stp q0, q1, [x5, #128]
    ldp q0, q1, [sp, #224]
    stp q0, q1, [x5, #160]
    ldp q0, q1, [sp, #256]
    stp q0, q1, [x5, #192]
    ldr q0,     [sp, #288]
    str q0,     [x5, #224]
    ldp q0, q1, [sp, #336]
    stp q0, q1, [x5, #240]
    ldp q0, q1, [sp, #368]
    stp q0, q1, [x5, #272]
    ldr x9, [sp, #432]
    mov x10, #3
    mov x11, #7
    cmp x9, #14
    csel x10, x11, x10, eq      // clears bit 3 so 8-block table rebuilds for new key
    str x10, [x5, #336]

.Lgcm_key_ready:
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

    // 8-Block (128B) Aggregated Karatsuba PMULL GHASH + Stitched AES-128/256-CTR (#673, #674)
    // Uncached break-even vs 4-block path is 1280B on Apple Silicon (#673); when 8-block H table
    // is already cached in ctx (#538), 256B wins immediately.
    mov x10, #1280
    ldr x8, [sp, #496]          // ctx_ptr
    cbz x8, 101f
    ldr x9, [x8, #336]
    tbz x9, #3, 101f
    mov x10, #256
101: cmp x24, x10
    b.lo .Lgcm_4blk_gen

    // Stack frame: [sp+0..63]=d8..d15, [sp+64..191]=preshifted H8..H1 (128B),
    //              [sp+192..255]=H_xor pairs {H8x,H7x}..{H2x,H1x} (64B)
    // Original sp is at [sp + 256]!
    sub sp, sp, #256
    stp d8,  d9,  [sp, #0]
    stp d10, d11, [sp, #16]
    stp d12, d13, [sp, #32]
    stp d14, d15, [sp, #48]
    // Reuse cached 8-block pre-shifted table in ctx+352 if present (#538)
    ldr x8, [sp, #752]          // ctx_ptr (sp_orig + 496)
    cbz x8, .Lgcm_8blk_stack
    add x15, x8, #352
    ldr x9, [x8, #336]
    tbz x9, #3, .Lgcm_8blk_build
    adr x8, .Lghash_poly
    ldp q31, q7, [x8]
    movi v30.16b, #0
    b .Lgcm_8blk_ready
.Lgcm_8blk_stack:
    add x15, sp, #64            // base of pre-shifted H table on stack
.Lgcm_8blk_build:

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

    // Pre-shift all 8 H powers [x15 + 0..112] left by 1 bit mod P(x) (#833)
    adr x8, .Lghash_poly
    ldp q31, q7, [x8]           // q31=(0xc2<<56, 0), q7=(1, 0xc2<<56)
    movi v30.16b, #0
    .irp hoff, 0,16,32,48,64,80,96,112
    ldr q0, [x15, #\hoff]
    shl  v4.2d, v0.2d, #1
    ushr v5.2d, v0.2d, #63
    ext  v6.16b, v30.16b, v5.16b, #8
    orr  v4.16b, v4.16b, v6.16b
    sshr v5.2d, v0.2d, #63
    dup  v5.2d, v5.d[1]
    and  v5.16b, v5.16b, v7.16b
    eor  v0.16b, v4.16b, v5.16b
    str  q0, [x15, #\hoff]
    .endr
    .irp kpair, 0,32,64,96
    ldp q0, q1, [x15, #\kpair]
    ext v4.16b, v0.16b, v0.16b, #8
    eor v0.16b, v0.16b, v4.16b
    ext v5.16b, v1.16b, v1.16b, #8
    eor v1.16b, v1.16b, v5.16b
    trn1 v0.2d, v0.2d, v1.2d
    str q0, [x15, #(128 + \kpair / 2)]
    .endr
    ldr x8, [sp, #752]
    cbz x8, .Lgcm_8blk_ready
    ldr x9, [x8, #336]
    orr x9, x9, #8              // mark 8-block shifted table cached
    str x9, [x8, #336]
.Lgcm_8blk_ready:
    // Preload rk[0..10] into v8..v18 (AES-256 loads rk[11..14] from [sp+496..544] in AES4_FINISH)
    add x0, sp, #320
    ldp q8,  q9,  [x0, #0]
    ldp q10, q11, [x0, #32]
    ldp q12, q13, [x0, #64]
    ldp q14, q15, [x0, #96]
    ldp q16, q17, [x0, #128]
    ldr q18, [x0, #160]

    // Load J0 (sp_orig+304 = sp+560), g_acc (sp_orig+400 = sp+656), ctr_inc={0,0,0,1} into v30
    ldr q19, [sp, #560]
    rev32 v19.16b, v19.16b
    ins v19.s[3], w27
    ldr q24, [sp, #656]
    adr x14, .Lgcm_c1234
    ldr q30, [x14, #0]          // {0, 0, 0, 1} kept in v30 — zero .Lgcm_c1234 reloads in loop!

.macro AES4_RND rk
    aese v0.16b, v\rk\().16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v\rk\().16b
    aesmc v1.16b, v1.16b
    aese v2.16b, v\rk\().16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v\rk\().16b
    aesmc v3.16b, v3.16b
.endm

// Generate 4 big-endian AES-CTR blocks v0..v3 from rev32'd v19 using in-register v30={0,0,0,1}
.macro GCM_CTR4
    add   v4.4s,  v30.4s, v30.4s
    rev32 v0.16b, v19.16b
    add   v1.4s,  v19.4s, v30.4s
    add   v2.4s,  v19.4s, v4.4s
    add   v3.4s,  v1.4s,  v4.4s
    add   v19.4s, v2.4s,  v4.4s
    rev32 v1.16b, v1.16b
    rev32 v2.16b, v2.16b
    rev32 v3.16b, v3.16b
.endm

// Complete AES-128/256 after round 8, specialized for Encrypt vs Decrypt and EOR3 vs EOR!
// Encrypt (is_dec=0): outputs CT directly into v25..v28 and stores [x25] (0 movs, 0 is_dec branches!)
// Decrypt (is_dec=1): loads CT directly into v25..v28, outputs PT in v0..v3 and stores [x25]
.macro AES4_FINISH_GCM is_dec, use_eor3
    cmp x28, #10
    b.ne 901f
    aese v0.16b, v17.16b
    aese v1.16b, v17.16b
    aese v2.16b, v17.16b
    aese v3.16b, v17.16b
.if \is_dec
    ldp q25, q26, [x23]
    ldp q27, q28, [x23, #32]
    add x23, x23, #64
.if \use_eor3
    eor3 v0.16b, v0.16b, v18.16b, v25.16b
    eor3 v1.16b, v1.16b, v18.16b, v26.16b
    eor3 v2.16b, v2.16b, v18.16b, v27.16b
    eor3 v3.16b, v3.16b, v18.16b, v28.16b
.else
    eor v0.16b, v0.16b, v18.16b
    eor v1.16b, v1.16b, v18.16b
    eor v2.16b, v2.16b, v18.16b
    eor v3.16b, v3.16b, v18.16b
    eor v0.16b, v0.16b, v25.16b
    eor v1.16b, v1.16b, v26.16b
    eor v2.16b, v2.16b, v27.16b
    eor v3.16b, v3.16b, v28.16b
.endif
    stp q0, q1, [x25]
    stp q2, q3, [x25, #32]
.else
    ldp q4, q5, [x23]
    ldp q6, q7, [x23, #32]
    add x23, x23, #64
.if \use_eor3
    eor3 v25.16b, v0.16b, v18.16b, v4.16b
    eor3 v26.16b, v1.16b, v18.16b, v5.16b
    eor3 v27.16b, v2.16b, v18.16b, v6.16b
    eor3 v28.16b, v3.16b, v18.16b, v7.16b
.else
    eor v0.16b, v0.16b, v18.16b
    eor v1.16b, v1.16b, v18.16b
    eor v2.16b, v2.16b, v18.16b
    eor v3.16b, v3.16b, v18.16b
    eor v25.16b, v0.16b, v4.16b
    eor v26.16b, v1.16b, v5.16b
    eor v27.16b, v2.16b, v6.16b
    eor v28.16b, v3.16b, v7.16b
.endif
    stp q25, q26, [x25]
    stp q27, q28, [x25, #32]
.endif
    add x25, x25, #64
    sub x24, x24, #64
    b 902f
901:
    AES4_RND 17
    AES4_RND 18
    ldp q4, q5, [sp, #496]
    ldp q6, q7, [sp, #528]
    AES4_RND 4
    AES4_RND 5
    aese v0.16b, v6.16b
    aese v1.16b, v6.16b
    aese v2.16b, v6.16b
    aese v3.16b, v6.16b
.if \is_dec
    ldp q25, q26, [x23]
    ldp q27, q28, [x23, #32]
    add x23, x23, #64
.if \use_eor3
    eor3 v0.16b, v0.16b, v7.16b, v25.16b
    eor3 v1.16b, v1.16b, v7.16b, v26.16b
    eor3 v2.16b, v2.16b, v7.16b, v27.16b
    eor3 v3.16b, v3.16b, v7.16b, v28.16b
.else
    eor v0.16b, v0.16b, v7.16b
    eor v1.16b, v1.16b, v7.16b
    eor v2.16b, v2.16b, v7.16b
    eor v3.16b, v3.16b, v7.16b
    eor v0.16b, v0.16b, v25.16b
    eor v1.16b, v1.16b, v26.16b
    eor v2.16b, v2.16b, v27.16b
    eor v3.16b, v3.16b, v28.16b
.endif
    stp q0, q1, [x25]
    stp q2, q3, [x25, #32]
.else
.if \use_eor3
    ldp q4, q5, [x23]
    ldp q6, q29, [x23, #32]
    add x23, x23, #64
    eor3 v25.16b, v0.16b, v7.16b, v4.16b
    eor3 v26.16b, v1.16b, v7.16b, v5.16b
    eor3 v27.16b, v2.16b, v7.16b, v6.16b
    eor3 v28.16b, v3.16b, v7.16b, v29.16b
.else
    eor v0.16b, v0.16b, v7.16b
    eor v1.16b, v1.16b, v7.16b
    eor v2.16b, v2.16b, v7.16b
    eor v3.16b, v3.16b, v7.16b
    ldp q4, q5, [x23]
    ldp q6, q7, [x23, #32]
    add x23, x23, #64
    eor v25.16b, v0.16b, v4.16b
    eor v26.16b, v1.16b, v5.16b
    eor v27.16b, v2.16b, v6.16b
    eor v28.16b, v3.16b, v7.16b
.endif
    stp q25, q26, [x25]
    stp q27, q28, [x25, #32]
.endif
    add x25, x25, #64
    sub x24, x24, #64
902:
.endm

// Dedicated 8-block (128B) stitched AES-GCM loop (specialized for Encrypt vs Decrypt & EOR3 vs EOR!)
.macro GCM_8BLK_LOOP label, is_dec, use_eor3
.p2align 6
\label:
    cmp x24, #128
    b.lo .Lgcm128_8blk_epi
    GCM_CTR4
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
.if \use_eor3
    pmull  v6.1q,  v27.1d, v23.1d
    pmull2 v7.1q,  v27.2d, v23.2d
    aese v2.16b, v10.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v10.16b
    aesmc v3.16b, v3.16b
    eor3 v20.16b, v20.16b, v4.16b, v6.16b
    eor3 v21.16b, v21.16b, v5.16b, v7.16b
    aese v0.16b, v11.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v11.16b
    aesmc v1.16b, v1.16b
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
.else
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
.endif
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
.if \use_eor3
    eor3 v22.16b, v4.16b, v5.16b, v6.16b
    eor  v22.16b, v22.16b, v7.16b
.else
    eor v22.16b, v4.16b, v5.16b
    eor v6.16b,  v6.16b, v7.16b
    eor v22.16b, v22.16b, v6.16b
.endif
    AES4_RND 15
    AES4_RND 16
    AES4_FINISH_GCM \is_dec, \use_eor3

    GCM_CTR4
    add w27, w27, #8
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
.if \use_eor3
    aese v2.16b, v9.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v9.16b
    aesmc v3.16b, v3.16b
    rev64 v28.16b, v28.16b
    ext   v28.16b, v28.16b, v28.16b, #8
    pmull  v6.1q,  v26.1d, v29.1d
    pmull2 v7.1q,  v26.2d, v29.2d
    ldp q23, q29, [x15, #96]
    aese v0.16b, v10.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v10.16b
    aesmc v1.16b, v1.16b
    eor3 v20.16b, v20.16b, v4.16b, v6.16b
    eor3 v21.16b, v21.16b, v5.16b, v7.16b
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
    pmull  v6.1q,  v28.1d, v29.1d
    pmull2 v7.1q,  v28.2d, v29.2d
    aese v2.16b, v11.16b
    aesmc v2.16b, v2.16b
    aese v3.16b, v11.16b
    aesmc v3.16b, v3.16b
    aese v0.16b, v12.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v12.16b
    aesmc v1.16b, v1.16b
    eor3 v20.16b, v20.16b, v4.16b, v6.16b
    eor3 v21.16b, v21.16b, v5.16b, v7.16b
.else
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
.endif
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
.if \use_eor3
    eor3 v4.16b,  v4.16b,  v5.16b,  v6.16b
    aese v0.16b, v15.16b
    aesmc v0.16b, v0.16b
    aese v1.16b, v15.16b
    aesmc v1.16b, v1.16b
    eor3 v22.16b, v22.16b, v4.16b,  v7.16b
    eor3 v22.16b, v22.16b, v20.16b, v21.16b
.else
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
.endif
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
.if \use_eor3
    eor3  v24.16b, v20.16b, v6.16b, v21.16b
.else
    eor   v20.16b, v20.16b, v6.16b
    eor   v24.16b, v20.16b, v21.16b
.endif
    AES4_FINISH_GCM \is_dec, \use_eor3
    b \label
.endm

    // --- PROLOGUE: Encrypt/Decrypt first 4 blocks (64B) into v25..v28 ---
    GCM_CTR4
    add w27, w27, #4
    .irp rki, 8,9,10,11,12,13,14,15,16
    AES4_RND \rki
    .endr
    ldr x9, [x21, #PE_HWCAP]
    cbnz x26, .Lgcm_8blk_pro_dec
    tbz x9, #HWCAP_BIT_SHA3, .Lgcm_8blk_pro_enc_no3
    AES4_FINISH_GCM 0, 1
    b .Lgcm128_8blk_enc_eor3
.Lgcm_8blk_pro_enc_no3:
    AES4_FINISH_GCM 0, 0
    b .Lgcm128_8blk_enc_eor
.Lgcm_8blk_pro_dec:
    tbz x9, #HWCAP_BIT_SHA3, .Lgcm_8blk_pro_dec_no3
    AES4_FINISH_GCM 1, 1
    b .Lgcm128_8blk_dec_eor3
.Lgcm_8blk_pro_dec_no3:
    AES4_FINISH_GCM 1, 0
    b .Lgcm128_8blk_dec_eor

// --- HOT 8-BLOCK (128B) STITCHED LOOPS: Dedicated Encrypt vs Decrypt & HWCAP_BIT_SHA3 EOR3 ---
    GCM_8BLK_LOOP .Lgcm128_8blk_enc_eor3, 0, 1
    GCM_8BLK_LOOP .Lgcm128_8blk_dec_eor3, 1, 1
    GCM_8BLK_LOOP .Lgcm128_8blk_enc_eor,  0, 0
    GCM_8BLK_LOOP .Lgcm128_8blk_dec_eor,  1, 0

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
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #512
    ret

// ============================================================================
// 3. Hardware AES-CBC (pe_aes_cbc: x0=key, x1=is256, x2=iv16, x3=in, x4=out, x5=len, x6=is_dec) -> writes out
// pe_aes_cbc_cached(..., x7=ctx_ptr or 0): caches expanded round keys in ctx (#538)
// Clobbers x0..x12, v0..v3, v5, v6, v16..v20, v31 (preserves x19..x28).
// ============================================================================
pe_aes_cbc:
    mov x7, #0
pe_aes_cbc_cached:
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
    str x7, [sp, #312]          // ctx_ptr
    mov x9, #10
    mov x10, #14
    cmp x1, #0
    csel x28, x10, x9, ne       // rounds

    // Check AES round-key cache in ctx_ptr (x7) (#538)
    cbz x7, .Lcbc_key_miss
    ldr x9, [x7, #336]
    mov x10, #5
    and x9, x9, x10             // bit 0 = rk valid, bit 2 = is256
    mov x10, #1
    mov x11, #5
    cmp x1, #0
    csel x10, x11, x10, ne
    cmp x9, x10
    b.ne .Lcbc_key_miss
    ldp x9, x10, [x0, #0]
    ldp x11, x12, [x7, #304]
    eor x9, x9, x11
    eor x10, x10, x12
    orr x9, x9, x10
    cbnz x9, .Lcbc_key_miss
    cbz x1, .Lcbc_key_hit
    ldp x9, x10, [x0, #16]
    ldp x11, x12, [x7, #320]
    eor x9, x9, x11
    eor x10, x10, x12
    orr x9, x9, x10
    cbnz x9, .Lcbc_key_miss
.Lcbc_key_hit:
    ldp q0, q1, [x7, #0]
    stp q0, q1, [sp, #64]
    ldp q0, q1, [x7, #32]
    stp q0, q1, [sp, #96]
    ldp q0, q1, [x7, #64]
    stp q0, q1, [sp, #128]
    ldp q0, q1, [x7, #96]
    stp q0, q1, [sp, #160]
    ldp q0, q1, [x7, #128]
    stp q0, q1, [sp, #192]
    ldr q0,     [x7, #160]
    str q0,     [sp, #224]
    cbz x1, .Lcbc_key_ready
    ldp q0, q1, [x7, #176]
    stp q0, q1, [sp, #240]
    ldp q0, q1, [x7, #208]
    stp q0, q1, [sp, #272]
    b .Lcbc_key_ready
.Lcbc_key_miss:
    cbz x7, 1f
    ldp x9, x10, [x0, #0]
    stp x9, x10, [x7, #304]
    cbz x1, 1f
    ldp x9, x10, [x0, #16]
    stp x9, x10, [x7, #320]
1:  mov x2, x1
    add x1, sp, #64
    bl pe_aes_keyexp
    ldr x7, [sp, #312]
    cbz x7, .Lcbc_key_ready
    ldp q0, q1, [sp, #64]
    stp q0, q1, [x7, #0]
    ldp q0, q1, [sp, #96]
    stp q0, q1, [x7, #32]
    ldp q0, q1, [sp, #128]
    stp q0, q1, [x7, #64]
    ldp q0, q1, [sp, #160]
    stp q0, q1, [x7, #96]
    ldp q0, q1, [sp, #192]
    stp q0, q1, [x7, #128]
    ldp q0, q1, [sp, #224]
    stp q0, q1, [x7, #160]
    ldp q0, q1, [sp, #256]
    stp q0, q1, [x7, #192]
    ldr q0,     [sp, #288]
    str q0,     [x7, #224]
    mov x10, #1
    mov x11, #5
    cmp x28, #14
    csel x10, x11, x10, eq
    str x10, [x7, #336]
.Lcbc_key_ready:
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
    // Precompute inverse round keys rk[1..rounds-1] once (#674)
    add x2, sp, #64
    mov x3, #1
.Lcbc_invrk:
    add x4, x2, x3, lsl #4
    ldr q1, [x4]
    aesimc v1.16b, v1.16b
    str q1, [x4]
    add x3, x3, #1
    cmp x3, x28
    b.lo .Lcbc_invrk

    // 4-block parallel AES-CBC decrypt loop (both AES-128 & AES-256, #674)
.Lcbc_dec4:
    cmp x26, #64
    b.lo .Lcbc_dec1
    ldp q17, q18, [x24], #32
    ldp q19, q20, [x24], #32
    mov v0.16b, v17.16b
    mov v1.16b, v18.16b
    mov v2.16b, v19.16b
    mov v3.16b, v20.16b
    add x3, x2, x28, lsl #4     // &rk[rounds]
    mov x4, x28
1:  ldr q5, [x3], #-16
    aesd v0.16b, v5.16b
    aesimc v0.16b, v0.16b
    aesd v1.16b, v5.16b
    aesimc v1.16b, v1.16b
    aesd v2.16b, v5.16b
    aesimc v2.16b, v2.16b
    aesd v3.16b, v5.16b
    aesimc v3.16b, v3.16b
    subs x4, x4, #1
    cmp x4, #1
    b.hi 1b
    ldr q5, [x2, #16]           // inv_rk[1]
    ldr q6, [x2, #0]            // rk[0]
    aesd v0.16b, v5.16b
    aesd v1.16b, v5.16b
    aesd v2.16b, v5.16b
    aesd v3.16b, v5.16b
    eor v0.16b, v0.16b, v6.16b
    eor v1.16b, v1.16b, v6.16b
    eor v2.16b, v2.16b, v6.16b
    eor v3.16b, v3.16b, v6.16b
    eor v0.16b, v0.16b, v16.16b
    eor v1.16b, v1.16b, v17.16b
    eor v2.16b, v2.16b, v18.16b
    eor v3.16b, v3.16b, v19.16b
    stp q0, q1, [x25], #32
    stp q2, q3, [x25], #32
    mov v16.16b, v20.16b
    sub x26, x26, #64
    b .Lcbc_dec4

.Lcbc_dec1:
    cmp x26, #16
    b.lo .Lcbc_done
    ldr q17, [x24], #16         // ct
    mov v0.16b, v17.16b
    add x3, x2, x28, lsl #4     // &rk[rounds]
    mov x4, x28
2:  ldr q1, [x3], #-16
    aesd v0.16b, v1.16b
    aesimc v0.16b, v0.16b
    subs x4, x4, #1
    cmp x4, #1
    b.hi 2b
    ldr q1, [x2, #16]           // inv_rk[1]
    aesd v0.16b, v1.16b
    ldr q1, [x2, #0]            // rk[0]
    eor v0.16b, v0.16b, v1.16b
    eor v0.16b, v0.16b, v16.16b
    str q0, [x25], #16
    mov v16.16b, v17.16b
    sub x26, x26, #16
    b .Lcbc_dec1

.Lcbc_done:
    str q16, [x23]
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #320
    ret

// ============================================================================
// 3b. Constant-Time Software AES-128/256 + GHASH + GCM + CBC Fallback (ARMv8.0-A base NEON only!)
//     Zero ARMv8 Crypto Extension instructions (no aese/aesd/aesmc/aesimc/pmull),
//     zero secret-dependent memory accesses (in-register 4x64B NEON tbl/tbx S-box),
//     zero secret-dependent branches!
// ============================================================================
.p2align 4
.Laes_sw_tables:
    // +0..255: FIPS 197 S-box
    .byte 0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76
    .byte 0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0
    .byte 0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15
    .byte 0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75
    .byte 0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84
    .byte 0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf
    .byte 0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8
    .byte 0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2
    .byte 0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73
    .byte 0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb
    .byte 0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79
    .byte 0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08
    .byte 0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a
    .byte 0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e
    .byte 0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf
    .byte 0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16
    // +256..511: FIPS 197 InvS-box
    .byte 0x52,0x09,0x6a,0xd5,0x30,0x36,0xa5,0x38,0xbf,0x40,0xa3,0x9e,0x81,0xf3,0xd7,0xfb
    .byte 0x7c,0xe3,0x39,0x82,0x9b,0x2f,0xff,0x87,0x34,0x8e,0x43,0x44,0xc4,0xde,0xe9,0xcb
    .byte 0x54,0x7b,0x94,0x32,0xa6,0xc2,0x23,0x3d,0xee,0x4c,0x95,0x0b,0x42,0xfa,0xc3,0x4e
    .byte 0x08,0x2e,0xa1,0x66,0x28,0xd9,0x24,0xb2,0x76,0x5b,0xa2,0x49,0x6d,0x8b,0xd1,0x25
    .byte 0x72,0xf8,0xf6,0x64,0x86,0x68,0x98,0x16,0xd4,0xa4,0x5c,0xcc,0x5d,0x65,0xb6,0x92
    .byte 0x6c,0x70,0x48,0x50,0xfd,0xed,0xb9,0xda,0x5e,0x15,0x46,0x57,0xa7,0x8d,0x9d,0x84
    .byte 0x90,0xd8,0xab,0x00,0x8c,0xbc,0xd3,0x0a,0xf7,0xe4,0x58,0x05,0xb8,0xb3,0x45,0x06
    .byte 0xd0,0x2c,0x1e,0x8f,0xca,0x3f,0x0f,0x02,0xc1,0xaf,0xbd,0x03,0x01,0x13,0x8a,0x6b
    .byte 0x3a,0x91,0x11,0x41,0x4f,0x67,0xdc,0xea,0x97,0xf2,0xcf,0xce,0xf0,0xb4,0xe6,0x73
    .byte 0x96,0xac,0x74,0x22,0xe7,0xad,0x35,0x85,0xe2,0xf9,0x37,0xe8,0x1c,0x75,0xdf,0x6e
    .byte 0x47,0xf1,0x1a,0x71,0x1d,0x29,0xc5,0x89,0x6f,0xb7,0x62,0x0e,0xaa,0x18,0xbe,0x1b
    .byte 0xfc,0x56,0x3e,0x4b,0xc6,0xd2,0x79,0x20,0x9a,0xdb,0xc0,0xfe,0x78,0xcd,0x5a,0xf4
    .byte 0x1f,0xdd,0xa8,0x33,0x88,0x07,0xc7,0x31,0xb1,0x12,0x10,0x59,0x27,0x80,0xec,0x5f
    .byte 0x60,0x51,0x7f,0xa9,0x19,0xb5,0x4a,0x0d,0x2d,0xe5,0x7a,0x9f,0x93,0xc9,0x9c,0xef
    .byte 0xa0,0xe0,0x3b,0x4d,0xae,0x2a,0xf5,0xb0,0xc8,0xeb,0xbb,0x3c,0x83,0x53,0x99,0x61
    .byte 0x17,0x2b,0x04,0x7e,0xba,0x77,0xd6,0x26,0xe1,0x69,0x14,0x63,0x55,0x21,0x0c,0x7d
    // +512..527: ShiftRows permute
    .byte 0,5,10,15, 4,9,14,3, 8,13,2,7, 12,1,6,11
    // +528..543: InvShiftRows permute
    .byte 0,13,10,7, 4,1,14,11, 8,5,2,15, 12,9,6,3
    // +544..559: Column Rot1 permute
    .byte 1,2,3,0, 5,6,7,4, 9,10,11,8, 13,14,15,12
    // +560..575: Rcon[10] + padding
    .byte 0x01,0x02,0x04,0x08,0x10,0x20,0x40,0x80,0x1b,0x36,0,0,0,0,0,0
.p2align 2

// pe_aes_keyexp_sw(x0=key_ptr, x1=rk_out[240B], x2=is256) -> writes rk_out (clobbers x3..x11, v0..v3, v5, v16..v31)
// Constant-time software AES key schedule (uses NEON in-register tbl/tbx S-box)
pe_aes_keyexp_sw:
    adr x9, .Laes_sw_tables
    ld1 {v16.16b, v17.16b, v18.16b, v19.16b}, [x9], #64
    ld1 {v20.16b, v21.16b, v22.16b, v23.16b}, [x9], #64
    ld1 {v24.16b, v25.16b, v26.16b, v27.16b}, [x9], #64
    ld1 {v28.16b, v29.16b, v30.16b, v31.16b}, [x9], #64
    add x9, x9, #304            // x9 = .Laes_sw_tables + 560 (Rcon)
    movi v5.16b, #64
    cbnz x2, .Laes_sw_k256

    // --- AES-128 ---
    ldr q0, [x0]
    str q0, [x1]
    mov x3, #0
1:  dup v2.4s, v0.s[3]
    tbl v3.16b, {v16.16b, v17.16b, v18.16b, v19.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v3.16b, {v20.16b, v21.16b, v22.16b, v23.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v3.16b, {v24.16b, v25.16b, v26.16b, v27.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v3.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v2.16b
    umov w4, v3.s[0]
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
    add x3, x3, #1
    add x11, x1, x3, lsl #4
    str q0, [x11]
    cmp x3, #10
    b.lo 1b
    ret

.Laes_sw_k256:
    ldp q0, q1, [x0]
    stp q0, q1, [x1]
    mov x3, #0
    add x11, x1, #32
2:  dup v2.4s, v1.s[3]
    tbl v3.16b, {v16.16b, v17.16b, v18.16b, v19.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v3.16b, {v20.16b, v21.16b, v22.16b, v23.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v3.16b, {v24.16b, v25.16b, v26.16b, v27.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v3.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v2.16b
    umov w4, v3.s[0]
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
    dup v2.4s, v0.s[3]
    tbl v3.16b, {v16.16b, v17.16b, v18.16b, v19.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v3.16b, {v20.16b, v21.16b, v22.16b, v23.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v3.16b, {v24.16b, v25.16b, v26.16b, v27.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v3.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v2.16b
    umov w4, v3.s[0]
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

// pe_aes_enc1_sw(v0=block, x0=rk, x1=rounds(10 or 14)) -> v0=encrypted (clobbers v0..v7, v16..v31, x2, x3, x9)
// Constant-time software AES single-block encrypt
pe_aes_enc1_sw:
    adr x9, .Laes_sw_tables
    ld1 {v16.16b, v17.16b, v18.16b, v19.16b}, [x9], #64
    ld1 {v20.16b, v21.16b, v22.16b, v23.16b}, [x9], #64
    ld1 {v24.16b, v25.16b, v26.16b, v27.16b}, [x9], #64
    ld1 {v28.16b, v29.16b, v30.16b, v31.16b}, [x9], #64
    ldr q7, [x9, #256]          // +512: ShiftRows permute
    ldr q4, [x9, #288]          // +544: Rot1 permute
    movi v5.16b, #64
    movi v6.16b, #0x1b
    mov x2, x0
    ldr q1, [x2], #16
    eor v0.16b, v0.16b, v1.16b
    sub x3, x1, #1
1:  // SubBytes (constant-time 4x64B in-register tbl/tbx)
    tbl v1.16b, {v16.16b, v17.16b, v18.16b, v19.16b}, v0.16b
    sub v2.16b, v0.16b, v5.16b
    tbx v1.16b, {v20.16b, v21.16b, v22.16b, v23.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v1.16b, {v24.16b, v25.16b, v26.16b, v27.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v1.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v2.16b
    // ShiftRows
    tbl v0.16b, {v1.16b}, v7.16b
    // MixColumns: out = a ^ sum(a) ^ xtime(a ^ rot1(a))
    tbl v1.16b, {v0.16b}, v4.16b
    eor v2.16b, v0.16b, v1.16b
    ushr v3.4s, v2.4s, #16
    sli  v3.4s, v2.4s, #16
    eor v3.16b, v2.16b, v3.16b
    cmlt v1.16b, v2.16b, #0
    and v1.16b, v1.16b, v6.16b
    add v2.16b, v2.16b, v2.16b
    eor v2.16b, v2.16b, v1.16b
    eor v0.16b, v0.16b, v3.16b
    eor v0.16b, v0.16b, v2.16b
    // AddRoundKey
    ldr q1, [x2], #16
    eor v0.16b, v0.16b, v1.16b
    subs x3, x3, #1
    b.ne 1b
    // Final round (SubBytes + ShiftRows + AddRoundKey, no MixColumns)
    tbl v1.16b, {v16.16b, v17.16b, v18.16b, v19.16b}, v0.16b
    sub v2.16b, v0.16b, v5.16b
    tbx v1.16b, {v20.16b, v21.16b, v22.16b, v23.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v1.16b, {v24.16b, v25.16b, v26.16b, v27.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v1.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v2.16b
    tbl v0.16b, {v1.16b}, v7.16b
    ldr q1, [x2]
    eor v0.16b, v0.16b, v1.16b
    ret

// pe_aes_dec1_sw(v0=block, x0=rk, x1=rounds(10 or 14)) -> v0=decrypted (clobbers v0..v7, v16..v31, x2, x3, x9)
// Constant-time software AES single-block decrypt
pe_aes_dec1_sw:
    adr x9, .Laes_sw_tables
    add x9, x9, #256            // +256: InvS-box
    ld1 {v16.16b, v17.16b, v18.16b, v19.16b}, [x9], #64
    ld1 {v20.16b, v21.16b, v22.16b, v23.16b}, [x9], #64
    ld1 {v24.16b, v25.16b, v26.16b, v27.16b}, [x9], #64
    ld1 {v28.16b, v29.16b, v30.16b, v31.16b}, [x9], #64
    ldr q7, [x9, #16]           // +528: InvShiftRows permute
    ldr q4, [x9, #32]           // +544: Rot1 permute
    movi v5.16b, #64
    movi v6.16b, #0x1b
    add x2, x0, x1, lsl #4      // &rk[rounds]
    ldr q1, [x2]
    eor v0.16b, v0.16b, v1.16b
    sub x3, x1, #1
1:  // InvShiftRows
    tbl v0.16b, {v0.16b}, v7.16b
    // InvSubBytes
    tbl v1.16b, {v16.16b, v17.16b, v18.16b, v19.16b}, v0.16b
    sub v2.16b, v0.16b, v5.16b
    tbx v1.16b, {v20.16b, v21.16b, v22.16b, v23.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v1.16b, {v24.16b, v25.16b, v26.16b, v27.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v1.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v2.16b
    // AddRoundKey
    sub x2, x2, #16
    ldr q2, [x2]
    eor v0.16b, v1.16b, v2.16b
    // InvMixColumns: pre-step x ^= xtime(xtime(x ^ rot2(x))), then MixColumns!
    ushr v2.4s, v0.4s, #16
    sli  v2.4s, v0.4s, #16
    eor v2.16b, v0.16b, v2.16b
    cmlt v1.16b, v2.16b, #0
    and v1.16b, v1.16b, v6.16b
    add v2.16b, v2.16b, v2.16b
    eor v2.16b, v2.16b, v1.16b
    cmlt v1.16b, v2.16b, #0
    and v1.16b, v1.16b, v6.16b
    add v2.16b, v2.16b, v2.16b
    eor v2.16b, v2.16b, v1.16b
    eor v0.16b, v0.16b, v2.16b
    // MixColumns
    tbl v1.16b, {v0.16b}, v4.16b
    eor v2.16b, v0.16b, v1.16b
    ushr v3.4s, v2.4s, #16
    sli  v3.4s, v2.4s, #16
    eor v3.16b, v2.16b, v3.16b
    cmlt v1.16b, v2.16b, #0
    and v1.16b, v1.16b, v6.16b
    add v2.16b, v2.16b, v2.16b
    eor v2.16b, v2.16b, v1.16b
    eor v0.16b, v0.16b, v3.16b
    eor v0.16b, v0.16b, v2.16b
    subs x3, x3, #1
    b.ne 1b
    // Final round (InvShiftRows + InvSubBytes + AddRoundKey rk[0])
    tbl v0.16b, {v0.16b}, v7.16b
    tbl v1.16b, {v16.16b, v17.16b, v18.16b, v19.16b}, v0.16b
    sub v2.16b, v0.16b, v5.16b
    tbx v1.16b, {v20.16b, v21.16b, v22.16b, v23.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v1.16b, {v24.16b, v25.16b, v26.16b, v27.16b}, v2.16b
    sub v2.16b, v2.16b, v5.16b
    tbx v1.16b, {v28.16b, v29.16b, v30.16b, v31.16b}, v2.16b
    ldr q2, [x0]
    eor v0.16b, v1.16b, v2.16b
    ret

// pe_ghash_mul_sw(v0=a, v1=b) -> v0=a*b in GF(2^128) (clobbers x6..x15, v0; 100% constant-time, 0 pmull, 0 secret branches/loads!)
pe_ghash_mul_sw:
    umov x8,  v0.d[1]           // x_hi
    umov x9,  v0.d[0]           // x_lo
    umov x10, v1.d[1]           // v_hi
    umov x11, v1.d[0]           // v_lo
    mov x12, #0                 // z_hi
    mov x13, #0                 // z_lo
    movz x14, #0xE100, lsl #48  // R = 0xE1 << 56
    mov x15, #64
1:  asr x7, x8, #63
    and x6, x10, x7
    eor x12, x12, x6
    and x6, x11, x7
    eor x13, x13, x6
    lsl x8, x8, #1
    sbfx x7, x11, #0, #1
    extr x11, x10, x11, #1
    lsr x10, x10, #1
    and x6, x14, x7
    eor x10, x10, x6
    subs x15, x15, #1
    b.ne 1b
    mov x15, #64
2:  asr x7, x9, #63
    and x6, x10, x7
    eor x12, x12, x6
    and x6, x11, x7
    eor x13, x13, x6
    lsl x9, x9, #1
    sbfx x7, x11, #0, #1
    extr x11, x10, x11, #1
    lsr x10, x10, #1
    and x6, x14, x7
    eor x10, x10, x6
    subs x15, x15, #1
    b.ne 2b
    ins v0.d[0], x13
    ins v0.d[1], x12
    ret

// pe_aes_gcm_sw(x0=key, x1=is256, x2=iv12, x3=aad, x4=aad_len,
//               [sp+0]=in, [sp+8]=in_len, [sp+16]=out, [sp+24]=tag16, [sp+32]=is_dec) -> x0=in_len or -1
// Clobbers x0..x15, v0..v7, v16..v31 (preserves x19..x28).
pe_aes_gcm_sw:
    sub sp, sp, #512
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..303]: rk[240B], [sp+304..319]: J0/ctr, [sp+320..335]: tag_mask,
    // [sp+336..351]: H1, [sp+400..415]: g_acc, [sp+416..431]: tmp16,
    // [sp+432]: rounds, [sp+440]: aad_len, [sp+448]: in, [sp+456]: in_len,
    // [sp+464]: out, [sp+472]: tag, [sp+480]: is_dec, [sp+488]: iv_ptr
    mov x9, #10
    mov x10, #14
    cmp x1, #0
    csel x9, x10, x9, ne
    str x9,  [sp, #432]
    str x4,  [sp, #440]
    str x2,  [sp, #488]
    mov x23, x3
    mov x24, x4
    ldr x9,  [x29, #512]
    str x9,  [sp, #448]
    ldr x9,  [x29, #520]
    str x9,  [sp, #456]
    ldr x9,  [x29, #528]
    str x9,  [sp, #464]
    ldr x9,  [x29, #536]
    str x9,  [sp, #472]
    ldr x9,  [x29, #544]
    str x9,  [sp, #480]

    // 1. Expand key
    mov x2, x1
    add x1, sp, #64
    bl pe_aes_keyexp_sw

    // 2. H1 = bswap(AES(0))
    movi v0.16b, #0
    add x0, sp, #64
    ldr x1, [sp, #432]
    bl pe_aes_enc1_sw
    rev64 v0.16b, v0.16b
    ext v0.16b, v0.16b, v0.16b, #8
    str q0, [sp, #336]

    // 3. J0 = IV12 || 0x00000001; tag_mask = AES(J0)
    ldr x9, [sp, #488]
    ldr x10, [x9, #0]
    ldr w11, [x9, #8]
    str x10, [sp, #304]
    str w11, [sp, #312]
    mov w12, #0x01000000
    str w12, [sp, #316]
    ldr q0, [sp, #304]
    add x0, sp, #64
    ldr x1, [sp, #432]
    bl pe_aes_enc1_sw
    str q0, [sp, #320]

    // 4. GHASH AAD
    movi v0.16b, #0
    str q0, [sp, #400]
.Lgcmsw_aad_lp:
    cmp x24, #16
    b.lo .Lgcmsw_aad_rem
    ldr q0, [x23], #16
    rev64 v0.16b, v0.16b
    ext v0.16b, v0.16b, v0.16b, #8
    ldr q1, [sp, #400]
    eor v0.16b, v0.16b, v1.16b
    ldr q1, [sp, #336]
    bl pe_ghash_mul_sw
    str q0, [sp, #400]
    sub x24, x24, #16
    b .Lgcmsw_aad_lp

.Lgcmsw_aad_rem:
    cbz x24, .Lgcmsw_ctr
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
    bl pe_ghash_mul_sw
    str q0, [sp, #400]

.Lgcmsw_ctr:
    ldr x23, [sp, #448]         // in
    ldr x24, [sp, #456]         // rem
    ldr x25, [sp, #464]         // out
    ldr x26, [sp, #480]         // is_dec
    mov w27, #2                 // ctr = 2
    ldr x28, [sp, #432]         // rounds

.Lgcmsw_1blk:
    cmp x24, #16
    b.lo .Lgcmsw_rem
    ldr q0, [sp, #304]
    rev w9, w27
    add w27, w27, #1
    ins v0.s[3], w9
    add x0, sp, #64
    mov x1, x28
    bl pe_aes_enc1_sw
    ldr q1, [x23], #16
    eor v0.16b, v0.16b, v1.16b
    str q0, [x25], #16
    cbz x26, 2f
    mov v0.16b, v1.16b
2:  rev64 v0.16b, v0.16b
    ext v0.16b, v0.16b, v0.16b, #8
    ldr q1, [sp, #400]
    eor v0.16b, v0.16b, v1.16b
    ldr q1, [sp, #336]
    bl pe_ghash_mul_sw
    str q0, [sp, #400]
    sub x24, x24, #16
    b .Lgcmsw_1blk

.Lgcmsw_rem:
    cbz x24, .Lgcmsw_fin
    ldr q0, [sp, #304]
    rev w9, w27
    ins v0.s[3], w9
    add x0, sp, #64
    mov x1, x28
    bl pe_aes_enc1_sw
    str q0, [sp, #304]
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
    csel w15, w12, w14, ne
    strb w15, [x10, x11]
    add x11, x11, #1
    b 3b
4:  ldr q0, [sp, #416]
    rev64 v0.16b, v0.16b
    ext v0.16b, v0.16b, v0.16b, #8
    ldr q1, [sp, #400]
    eor v0.16b, v0.16b, v1.16b
    ldr q1, [sp, #336]
    bl pe_ghash_mul_sw
    str q0, [sp, #400]

.Lgcmsw_fin:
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
    bl pe_ghash_mul_sw
    rev64 v0.16b, v0.16b
    ext v0.16b, v0.16b, v0.16b, #8
    ldr q1, [sp, #320]
    eor v0.16b, v0.16b, v1.16b
    str q0, [sp, #416]

    ldr x10, [sp, #472]
    cbnz x26, .Lgcmsw_verify
    str q0, [x10]
    ldr x0, [sp, #456]
    b .Lgcmsw_done

.Lgcmsw_verify:
    add x0, sp, #416
    mov x1, x10
    mov x2, #16
    bl pe_ct_memcmp
    cbz x0, 5f
    ldr x0, [sp, #464]
    mov w1, #0
    ldr x2, [sp, #456]
    bl pe_memset
    mov x0, #-1
    b .Lgcmsw_done
5:  ldr x0, [sp, #456]

.Lgcmsw_done:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #512
    ret

// pe_aes_cbc_tls(x0=key, x1=is256, x2=iv16, x3=in, x4=out, x5=len, x6=is_dec) -> writes out
// pe_aes_cbc_tls_cached(..., x7=ctx_ptr or 0) (#538)
// Checks HWCAP_BIT_AES via x21=bss_ptr and dispatches to HW pe_aes_cbc_cached or SW pe_aes_cbc_sw (clobbers x0..x12, v0..v7, v16..v31; preserves x19..x28).
pe_aes_cbc_tls:
    mov x7, #0
pe_aes_cbc_tls_cached:
    mov x11, x30
    add x8, x21, #PE_HWCAP
    bl pe_hwcap
    mov x30, x11
    tbz x9, #HWCAP_BIT_AES, pe_aes_cbc_sw
    b pe_aes_cbc_cached

// pe_aes_cbc_sw(x0=key, x1=is256, x2=iv16, x3=in, x4=out, x5=len, x6=is_dec) -> writes out (clobbers x0..x11, v0..v7, v16..v31; preserves x19..x28)
pe_aes_cbc_sw:
    sub sp, sp, #352
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..303]: rk[240B], [sp+304..319]: prev(iv), [sp+320..335]: ct_tmp
    mov x23, x2
    mov x24, x3
    mov x25, x4
    mov x26, x5
    mov x27, x6
    mov x9, #10
    mov x10, #14
    cmp x1, #0
    csel x28, x10, x9, ne
    mov x2, x1
    add x1, sp, #64
    bl pe_aes_keyexp_sw
    ldr q0, [x23]
    str q0, [sp, #304]
    cbnz x27, .Lcbcsw_dec

.Lcbcsw_enc:
    cmp x26, #16
    b.lo .Lcbcsw_done
    ldr q0, [x24], #16
    ldr q1, [sp, #304]
    eor v0.16b, v0.16b, v1.16b
    add x0, sp, #64
    mov x1, x28
    bl pe_aes_enc1_sw
    str q0, [x25], #16
    str q0, [sp, #304]
    sub x26, x26, #16
    b .Lcbcsw_enc

.Lcbcsw_dec:
    cmp x26, #16
    b.lo .Lcbcsw_done
    ldr q0, [x24], #16
    str q0, [sp, #320]
    add x0, sp, #64
    mov x1, x28
    bl pe_aes_dec1_sw
    ldr q1, [sp, #304]
    eor v0.16b, v0.16b, v1.16b
    str q0, [x25], #16
    ldr q0, [sp, #320]
    str q0, [sp, #304]
    sub x26, x26, #16
    b .Lcbcsw_dec

.Lcbcsw_done:
    ldr q0, [sp, #304]
    str q0, [x23]
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #352
    ret

// ============================================================================
// 4. NEON 4-Block ChaCha20 + 64-bit Poly1305 (RFC 8439)
// ============================================================================
// pe_chacha20_block(x0=key32, w1=ctr, x2=nonce12, x3=out64) -> writes out64 (clobbers x9..x12, v0..v8)
pe_chacha20_block:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    // Build initial state at [sp+16..79]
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
1:  // Column round (4 columns in parallel!) — uses caller-saved v16 (never clobbers d8!) + sri
    add v0.4s, v0.4s, v1.4s
    eor v3.16b, v3.16b, v0.16b
    rev32 v3.8h, v3.8h
    add v2.4s, v2.4s, v3.4s
    eor v1.16b, v1.16b, v2.16b
    shl v16.4s, v1.4s, #12
    sri v16.4s, v1.4s, #20
    mov v1.16b, v16.16b
    add v0.4s, v0.4s, v1.4s
    eor v3.16b, v3.16b, v0.16b
    shl v16.4s, v3.4s, #8
    sri v16.4s, v3.4s, #24
    mov v3.16b, v16.16b
    add v2.4s, v2.4s, v3.4s
    eor v1.16b, v1.16b, v2.16b
    shl v16.4s, v1.4s, #7
    sri v16.4s, v1.4s, #25
    mov v1.16b, v16.16b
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
    shl v16.4s, v1.4s, #12
    sri v16.4s, v1.4s, #20
    mov v1.16b, v16.16b
    add v0.4s, v0.4s, v1.4s
    eor v3.16b, v3.16b, v0.16b
    shl v16.4s, v3.4s, #8
    sri v16.4s, v3.4s, #24
    mov v3.16b, v16.16b
    add v2.4s, v2.4s, v3.4s
    eor v1.16b, v1.16b, v2.16b
    shl v16.4s, v1.4s, #7
    sri v16.4s, v1.4s, #25
    mov v1.16b, v16.16b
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
    ldp x29, x30, [sp], #80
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

// pe_chacha20_xor(x0=key32, w1=ctr, x2=nonce12, x3=in, x4=out, x5=len) -> writes out (clobbers x0..x3, x9..x12, v0..v7, v16..v28, v30 and upper v8..v15; preserves x19..x28, d8..d15)
// Uses 4-block NEON loop for >= 256B AND 4-block NEON stack buffer for 65..255B (#675)
pe_chacha20_xor:
    stp x29, x30, [sp, #-400]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    stp d8,  d9,  [sp, #64]
    stp d10, d11, [sp, #80]
    stp d12, d13, [sp, #96]
    stp d14, d15, [sp, #112]
    // [sp+128..383]: 256B keystream buffer for tail < 256B (#675)
    mov x23, x0                 // key
    mov w24, w1                 // ctr
    mov x25, x2                 // nonce
    mov x26, x3                 // in
    mov x27, x4                 // out
    mov x28, x5                 // rem

    cmp x28, #64
    b.ls .Lcc_tail64

    // Load constant + key + initial row3 into v16..v19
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
    cmp x28, #64
    b.ls .Lcc_tail64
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

// 4-block row-vector ChaCha20 half-round macro (#833)
.macro CC_4BLK_QROUND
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
    sri  v24.4s, v1.4s,  #20
    sri  v25.4s, v5.4s,  #20
    sri  v26.4s, v9.4s,  #20
    sri  v27.4s, v13.4s, #20
    // a += b; d ^= a; d <<<= 8 (1-cycle TBL)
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
    sri  v1.4s,  v24.4s, #25
    sri  v5.4s,  v25.4s, #25
    sri  v9.4s,  v26.4s, #25
    sri  v13.4s, v27.4s, #25
.endm

    mov x12, #10
.Lcc_256_rnd:
    CC_4BLK_QROUND
    // Diagonalize all 4 blocks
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
    CC_4BLK_QROUND
    // Un-diagonalize all 4 blocks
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

    // Feedforward initial state for all 4 blocks
    add v0.4s, v0.4s, v16.4s
    add v1.4s, v1.4s, v17.4s
    add v2.4s, v2.4s, v18.4s
    add v3.4s, v3.4s, v19.4s
    add v28.4s, v19.4s, v20.4s
    add v4.4s, v4.4s, v16.4s
    add v5.4s, v5.4s, v17.4s
    add v6.4s, v6.4s, v18.4s
    add v7.4s, v7.4s, v28.4s
    add v28.4s, v19.4s, v21.4s
    add v8.4s,  v8.4s,  v16.4s
    add v9.4s,  v9.4s,  v17.4s
    add v10.4s, v10.4s, v18.4s
    add v11.4s, v11.4s, v28.4s
    add v28.4s, v19.4s, v22.4s
    add v12.4s, v12.4s, v16.4s
    add v13.4s, v13.4s, v17.4s
    add v14.4s, v14.4s, v18.4s
    add v15.4s, v15.4s, v28.4s

    cmp x28, #256
    b.lo .Lcc_tail_4blk

    // Full 256-byte direct XOR
    ldp q24, q25, [x26, #0]
    ldp q26, q27, [x26, #32]
    eor v0.16b, v0.16b, v24.16b
    eor v1.16b, v1.16b, v25.16b
    eor v2.16b, v2.16b, v26.16b
    eor v3.16b, v3.16b, v27.16b
    stp q0, q1, [x27, #0]
    stp q2, q3, [x27, #32]
    ldp q24, q25, [x26, #64]
    ldp q26, q27, [x26, #96]
    eor v4.16b, v4.16b, v24.16b
    eor v5.16b, v5.16b, v25.16b
    eor v6.16b, v6.16b, v26.16b
    eor v7.16b, v7.16b, v27.16b
    stp q4, q5, [x27, #64]
    stp q6, q7, [x27, #96]
    ldp q24, q25, [x26, #128]
    ldp q26, q27, [x26, #160]
    eor v8.16b,  v8.16b,  v24.16b
    eor v9.16b,  v9.16b,  v25.16b
    eor v10.16b, v10.16b, v26.16b
    eor v11.16b, v11.16b, v27.16b
    stp q8,  q9,  [x27, #128]
    stp q10, q11, [x27, #160]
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

.Lcc_tail_4blk:
    // 65..255B tail: spill 256B keystream to [sp+128..383] and XOR in 16B NEON chunks + tail (#675)
    stp q0,  q1,  [sp, #128]
    stp q2,  q3,  [sp, #160]
    stp q4,  q5,  [sp, #192]
    stp q6,  q7,  [sp, #224]
    stp q8,  q9,  [sp, #256]
    stp q10, q11, [sp, #288]
    stp q12, q13, [sp, #320]
    stp q14, q15, [sp, #352]
    b .Lcc_xor_ks

.Lcc_tail64:
    cbz x28, 9f
    mov x0, x23
    mov w1, w24
    mov x2, x25
    add x3, sp, #128
    bl pe_chacha20_block
.Lcc_xor_ks:
    add x9, sp, #128
    mov x10, #0
2:  sub x11, x28, x10
    cmp x11, #16
    b.lo 3f
    ldr q0, [x26, x10]
    ldr q1, [x9, x10]
    eor v0.16b, v0.16b, v1.16b
    str q0, [x27, x10]
    add x10, x10, #16
    b 2b
3:  cmp x10, x28
    b.hs 9f
    ldrb w11, [x26, x10]
    ldrb w12, [x9, x10]
    eor w11, w11, w12
    strb w11, [x27, x10]
    add x10, x10, #1
    b 3b
9:  ldp d14, d15, [sp, #112]
    ldp d12, d13, [sp, #96]
    ldp d10, d11, [sp, #80]
    ldp d8,  d9,  [sp, #64]
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #400
    ret

// Poly1305 (64-bit mul/umulh mod 2^130 - 5!)
// State layout (64 bytes): [0]=r0, [8]=r1, [16]=h0, [24]=h1, [32]=h2, [40]=pad0, [48]=pad1
// pe_poly_init(x0=st64, x1=key32) -> initializes st64 (clobbers x2..x5)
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

// Single 16-byte Poly1305 multiply & partial reduce mod 2^130-5 split into 4 parts for stitching (#833).
// Inputs: (h0=x6, h1=x7, h2=x8), clamped (r0=x4, r1=x5), s1=x9=(5/4)*r1, block=(x1, x2, hibit=x3).
// Since clamped r0, r1 < 2^60 and s1 < 2^61, d1_hi stays below 2^62 and never carries past bit 127.
.macro POLY_PART1
    adds  x6, x6, x1
    adcs  x7, x7, x2
    adc   x8, x8, x3
    mul   x10, x6, x4
    umulh x11, x6, x4
    mul   x12, x7, x9
    umulh x13, x7, x9
.endm

.macro POLY_PART2
    adds  x10, x10, x12
    adc   x11, x11, x13
    mul   x12, x6, x5
    umulh x13, x6, x5
    adds  x11, x11, x12
    adc   x13, x13, xzr
.endm

.macro POLY_PART3
    mul   x12, x7, x4
    umulh x14, x7, x4
    adds  x11, x11, x12
    adc   x13, x13, x14
    mul   x12, x8, x9
    umulh x14, x8, x9
.endm

.macro POLY_PART4
    adds  x11, x11, x12
    adc   x13, x13, x14
    mul   x12, x8, x4
    adds  x13, x13, x12
    and   x8,  x13, #3
    lsr   x14, x13, #2
    add   x14, x14, x14, lsl #2
    adds  x6,  x10, x14
    adcs  x7,  x11, xzr
    adc   x8,  x8,  xzr
.endm

.macro POLY_STEP
    POLY_PART1
    POLY_PART2
    POLY_PART3
    POLY_PART4
.endm

// pe_poly_block(x0=st64, x1=t0, x2=t1, x3=hibit) -> updates st64 (clobbers x4..x14)
pe_poly_block:
    ldp x4, x5, [x0, #0]        // r0, r1
    add x9, x5, x5, lsr #2      // s1 = (5/4)*r1 (r1 is clamped multiple of 4)
    ldp x6, x7, [x0, #16]       // h0, h1
    ldr x8, [x0, #32]           // h2
    POLY_STEP
    stp x6, x7, [x0, #16]
    str x8, [x0, #32]
    ret

// pe_poly_update_padded(x0=st64, x1=data, x2=len) -> updates st64 (clobbers x0..x14; preserves x19..x28)
pe_poly_update_padded:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    str x25, [sp, #32]
    mov x23, x0
    mov x24, x1
    mov x25, x2

    ldp x4, x5, [x23, #0]       // r0, r1
    add x9, x5, x5, lsr #2      // s1 = (5/4)*r1
    ldp x6, x7, [x23, #16]      // h0, h1
    ldr x8, [x23, #32]          // h2
    mov x3, #1

.p2align 4
1:  cmp x25, #16
    b.lo 2f
    ldp x1, x2, [x24], #16
    POLY_STEP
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

// pe_poly_final(x0=st64, x1=tag16) -> writes tag16 (clobbers x2..x10)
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
// STITCHED Transposed 4-Block NEON ChaCha20 + Scalar Poly1305 (Encrypt & Decrypt, #675, #833)
// pe_chacha_poly_stitch_enc(x0=key32, x1=nonce12, x2=in, x3=out, x4=len, x5=poly_st64) -> writes out, updates poly_st64 (clobbers x0..x14, x16, x17, v0..v7, v16..v28, v30 and upper v8..v15; preserves x19..x28, d8..d15)
// pe_chacha_poly_stitch_dec(x0=key32, x1=nonce12, x2=in, x3=out, x4=len, x5=poly_st64) -> writes out, updates poly_st64 (same clobbers)
// ============================================================================
.macro CC_TR_INIT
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
.endm

// 2-way parallel Poly1305: h' = (h + m0) * r^2 + m1 * r mod (2^130 - 5) (32B per step, halves serial chain!)
// Registers:
//   x0 = msg ptr (+32/step), x3 = 1 (hibit), x4,x5,x9 = r0,r1,s1
//   x6,x7,x8 = h0,h1,h2 (h2 <= 5), x19,x20,x22 = q0,q1,q2 (r^2 mod p, q2 <= 3)
//   [sp+160..200] = u0,u1,u2 (2^64*r^2 mod p), v0,v1,v2 (2^128*r^2 mod p)
//   x1,x2,x10..x15,x17 = scratch
.macro POLY2_PART_A
    // Independent of h! Compute m1 * r -> (d0=x10, d1=x11, d2=x15)
    ldp   x1, x2, [x0, #16]
    mul   x10, x1, x4
    umulh x11, x1, x4
    mul   x12, x2, x9
    umulh x13, x2, x9
    adds  x10, x10, x12
    adc   x11, x11, x13
.endm

.macro POLY2_PART_B
    mul   x12, x1, x5
    umulh x15, x1, x5
    adds  x11, x11, x12
    adc   x15, x15, xzr
    mul   x12, x2, x4
    umulh x13, x2, x4
    adds  x11, x11, x12
    adc   x15, x15, x13
    adds  x11, x11, x9              // + hibit(1) * s1
    adc   x15, x15, x4              // + hibit(1) * r0
.endm

.macro POLY2_PART_C
    ldp   x1, x2, [x0], #32
    adds  x6, x6, x1                // a0
    adcs  x7, x7, x2                // a1
    adc   x8, x8, x3                // a2 (1..7)
    mul   x12, x6, x19              // a0 * q0
    umulh x13, x6, x19
    adds  x10, x10, x12
    adcs  x11, x11, x13
    adcs  x15, x15, xzr
    adc   x17, xzr, xzr             // d3
.endm

.macro POLY2_PART_D
    mul   x12, x6, x20              // a0 * q1
    umulh x13, x6, x20
    adds  x11, x11, x12
    adcs  x15, x15, x13
    adc   x17, x17, xzr
    mul   x12, x6, x22              // a0 * q2
    umulh x13, x6, x22
    adds  x15, x15, x12
    adc   x17, x17, x13
.endm

.macro POLY2_PART_E
    ldp   x1, x2, [sp, #160]        // u0, u1
    mul   x12, x7, x1               // a1 * u0
    umulh x13, x7, x1
    adds  x10, x10, x12
    adcs  x11, x11, x13
    adcs  x15, x15, xzr
    adc   x17, x17, xzr
    mul   x12, x7, x2               // a1 * u1
    umulh x13, x7, x2
    adds  x11, x11, x12
    adcs  x15, x15, x13
    adc   x17, x17, xzr
.endm

.macro POLY2_PART_F
    ldp   x1, x2, [sp, #176]        // u2, v0
    mul   x12, x7, x1               // a1 * u2
    umulh x13, x7, x1
    adds  x15, x15, x12
    adc   x17, x17, x13
    mul   x12, x8, x2               // a2 * v0
    umulh x13, x8, x2
    adds  x10, x10, x12
    adcs  x11, x11, x13
    adcs  x15, x15, xzr
    adc   x17, x17, xzr
.endm

.macro POLY2_PART_G
    ldp   x1, x2, [sp, #192]        // v1, v2
    mul   x12, x8, x1               // a2 * v1
    umulh x13, x8, x1
    adds  x11, x11, x12
    adcs  x15, x15, x13
    adc   x17, x17, xzr
    mul   x12, x8, x2               // a2 * v2
    adds  x15, x15, x12
    adc   x17, x17, xzr
.endm

.macro POLY2_PART_H
    // Exact 256-bit reduction of (d0=x10, d1=x11, d2=x15, d3=x17<=13) mod 2^130-5 -> (h0=x6, h1=x7, h2=x8<=5)
    and   x12, x15, #~3
    extr  x13, x17, x15, #2
    and   x8,  x15, #3
    adds  x6,  x10, x12
    adcs  x7,  x11, x17
    adc   x8,  x8,  xzr
    lsr   x17, x17, #2
    adds  x6,  x6,  x13
    adcs  x7,  x7,  x17
    adc   x8,  x8,  xzr
.endm

// Transposed 4-block ChaCha20 half-round with sri (lower latency than usra), interleaved with 2-way Poly1305
// poly_half: 0 = none, 1 = POLY2_PART_A..D, 2 = POLY2_PART_E..H
.macro CC_TR_HALF b0, b1, b2, b3, c0, c1, c2, c3, d0, d1, d2, d3, poly_half
    add v0.4s, v0.4s, v\b0\().4s
    add v1.4s, v1.4s, v\b1\().4s
    add v2.4s, v2.4s, v\b2\().4s
    add v3.4s, v3.4s, v\b3\().4s
.if \poly_half == 1
    POLY2_PART_A
.elseif \poly_half == 2
    POLY2_PART_E
.endif
    eor v\d0\().16b, v\d0\().16b, v0.16b
    eor v\d1\().16b, v\d1\().16b, v1.16b
    eor v\d2\().16b, v\d2\().16b, v2.16b
    eor v\d3\().16b, v\d3\().16b, v3.16b
    rev32 v\d0\().8h, v\d0\().8h
    rev32 v\d1\().8h, v\d1\().8h
    rev32 v\d2\().8h, v\d2\().8h
    rev32 v\d3\().8h, v\d3\().8h
    add v\c0\().4s, v\c0\().4s, v\d0\().4s
    add v\c1\().4s, v\c1\().4s, v\d1\().4s
    add v\c2\().4s, v\c2\().4s, v\d2\().4s
    add v\c3\().4s, v\c3\().4s, v\d3\().4s
.if \poly_half == 1
    POLY2_PART_B
.elseif \poly_half == 2
    POLY2_PART_F
.endif
    eor v\b0\().16b, v\b0\().16b, v\c0\().16b
    eor v\b1\().16b, v\b1\().16b, v\c1\().16b
    eor v\b2\().16b, v\b2\().16b, v\c2\().16b
    eor v\b3\().16b, v\b3\().16b, v\c3\().16b
    shl  v24.4s, v\b0\().4s, #12
    shl  v25.4s, v\b1\().4s, #12
    shl  v26.4s, v\b2\().4s, #12
    shl  v27.4s, v\b3\().4s, #12
    sri  v24.4s, v\b0\().4s, #20
    sri  v25.4s, v\b1\().4s, #20
    sri  v26.4s, v\b2\().4s, #20
    sri  v27.4s, v\b3\().4s, #20
    add v0.4s, v0.4s, v24.4s
    add v1.4s, v1.4s, v25.4s
    add v2.4s, v2.4s, v26.4s
    add v3.4s, v3.4s, v27.4s
.if \poly_half == 1
    POLY2_PART_C
.elseif \poly_half == 2
    POLY2_PART_G
.endif
    eor v\d0\().16b, v\d0\().16b, v0.16b
    eor v\d1\().16b, v\d1\().16b, v1.16b
    eor v\d2\().16b, v\d2\().16b, v2.16b
    eor v\d3\().16b, v\d3\().16b, v3.16b
    tbl v\d0\().16b, {v\d0\().16b}, v30.16b
    tbl v\d1\().16b, {v\d1\().16b}, v30.16b
    tbl v\d2\().16b, {v\d2\().16b}, v30.16b
    tbl v\d3\().16b, {v\d3\().16b}, v30.16b
    add v\c0\().4s, v\c0\().4s, v\d0\().4s
    add v\c1\().4s, v\c1\().4s, v\d1\().4s
    add v\c2\().4s, v\c2\().4s, v\d2\().4s
    add v\c3\().4s, v\c3\().4s, v\d3\().4s
.if \poly_half == 1
    POLY2_PART_D
.elseif \poly_half == 2
    POLY2_PART_H
.endif
    eor v24.16b, v24.16b, v\c0\().16b
    eor v25.16b, v25.16b, v\c1\().16b
    eor v26.16b, v26.16b, v\c2\().16b
    eor v27.16b, v27.16b, v\c3\().16b
    shl  v\b0\().4s, v24.4s, #7
    shl  v\b1\().4s, v25.4s, #7
    shl  v\b2\().4s, v26.4s, #7
    shl  v\b3\().4s, v27.4s, #7
    sri  v\b0\().4s, v24.4s, #25
    sri  v\b1\().4s, v25.4s, #25
    sri  v\b2\().4s, v26.4s, #25
    sri  v\b3\().4s, v27.4s, #25
.endm

.macro CC_TR_DBL_RND
    CC_TR_HALF 4, 5, 6, 7,  8, 9, 10, 11,  12, 13, 14, 15, 0
    CC_TR_HALF 5, 6, 7, 4,  10, 11, 8, 9,  15, 12, 13, 14, 0
.endm

.macro CC_TR_STITCH_DBL_RND
    CC_TR_HALF 4, 5, 6, 7,  8, 9, 10, 11,  12, 13, 14, 15, 1
    CC_TR_HALF 5, 6, 7, 4,  10, 11, 8, 9,  15, 12, 13, 14, 2
.endm

.macro CC_TR_XOR_OUT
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
.endm

.p2align 4
.Lcc_t_lanes:
    .long 0, 1, 2, 3
    .long 4, 4, 4, 4

pe_chacha_poly_stitch_enc:
    mov x6, #0
    b pe_chacha_poly_stitch
pe_chacha_poly_stitch_dec:
    mov x6, #1

// pe_chacha_poly_stitch(x0=key32, x1=nonce12, x2=in, x3=out, x4=len, x5=poly_st64, x6=is_dec) -> writes out, updates poly_st64 (clobbers x0..x17, v0..v7, v16..v28, v30 and upper v8..v15; preserves x19..x28, d8..d15)
pe_chacha_poly_stitch:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    stp d8,  d9,  [sp, #96]
    stp d10, d11, [sp, #112]
    stp d12, d13, [sp, #128]
    stp d14, d15, [sp, #144]
    str x6, [sp, #208]          // is_dec

    mov x23, x0                 // key32
    mov x24, x1                 // nonce12
    mov x26, x2                 // in
    mov x27, x3                 // out
    mov x28, x4                 // rem
    mov x25, x5                 // poly_st64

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

    ldp x4, x5, [x25, #0]       // r0, r1
    add x9, x5, x5, lsr #2      // s1 = (5/4)*r1

    // Precompute R2 = r^2 mod (2^130-5) -> (x19, x20, x22) with q2 <= 3,
    // U = 2^64 * R2 mod (2^130-5) -> [sp+160..176], V = 2^128 * R2 mod (2^130-5) -> [sp+184..200]
    mov x6, #0
    mov x7, #0
    mov x8, #0
    mov x1, x4
    mov x2, x5
    mov x3, #0
    POLY_STEP
    lsr  x14, x8, #2
    and  x22, x8, #3
    add  x14, x14, x14, lsl #2
    adds x19, x6, x14
    adcs x20, x7, xzr
    adc  x22, x22, xzr          // R2 = (q0=x19, q1=x20, q2=x22 <= 3)

    and  x10, x20, #~3
    extr x11, x22, x20, #2
    and  x14, x20, #3
    adds x12, x10, x11
    adcs x13, x19, x22
    adc  x14, x14, xzr
    lsr  x10, x14, #2
    and  x14, x14, #3
    add  x10, x10, x10, lsl #2
    adds x12, x12, x10
    adcs x13, x13, xzr
    adc  x14, x14, xzr          // U = (u0=x12, u1=x13, u2=x14 <= 3)
    stp  x12, x13, [sp, #160]
    str  x14, [sp, #176]

    and  x10, x13, #~3
    extr x11, x14, x13, #2
    and  x15, x13, #3
    adds x10, x10, x11
    adcs x13, x12, x14
    adc  x15, x15, xzr
    lsr  x11, x15, #2
    and  x15, x15, #3
    add  x11, x11, x11, lsl #2
    adds x10, x10, x11
    adcs x13, x13, xzr
    adc  x15, x15, xzr          // V = (v0=x10, v1=x13, v2=x15 <= 3)
    str  x10, [sp, #184]
    stp  x13, x15, [sp, #192]

    ldp x6, x7, [x25, #16]      // h0, h1
    ldr x8, [x25, #32]          // h2
    mov x3, #1                  // hibit = 1

    ldr x17, [sp, #208]
    cbnz x17, .Lcp_dec_stitch_loop

    // --- ENCRYPT PROLOGUE: Encrypt first 256B, then 2-way Poly1305 lags by 256B ---
    mov x0, x27                 // poly_ptr = out
    CC_TR_INIT
    mov x16, #10
.Lcp_pro_rnd:
    CC_TR_DBL_RND
    subs x16, x16, #1
    b.ne .Lcp_pro_rnd
    CC_TR_XOR_OUT

.p2align 6
.Lcp_stitch_loop:
    cmp x28, #256
    b.lo .Lcp_stitch_epilogue
    CC_TR_INIT
    mov x16, #8
.Lcp_st_rnd8:
    CC_TR_STITCH_DBL_RND
    subs x16, x16, #1
    b.ne .Lcp_st_rnd8
    mov x16, #2
.Lcp_st_rnd2:
    CC_TR_DBL_RND
    subs x16, x16, #1
    b.ne .Lcp_st_rnd2
    CC_TR_XOR_OUT
    b .Lcp_stitch_loop

.Lcp_stitch_epilogue:
    stp x6, x7, [x25, #16]
    str x8, [x25, #32]
    mov x1, x0
    mov x0, x25
    mov x2, #256
    bl pe_poly_update_padded
    cbz x28, .Lcp_st_done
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
    b .Lcp_st_done

// --- DECRYPT STITCHED LOOP: 2-way Poly1305 reads current 256B of [in] BEFORE XOR writes [out] (#675) ---
.p2align 6
.Lcp_dec_stitch_loop:
    cmp x28, #256
    b.lo .Lcp_dec_stitch_tail
    mov x0, x26                 // poly_ptr = current in[0..255] (safe even if in == out!)
    CC_TR_INIT
    mov x16, #8
.Lcp_dec_rnd8:
    CC_TR_STITCH_DBL_RND
    subs x16, x16, #1
    b.ne .Lcp_dec_rnd8
    mov x16, #2
.Lcp_dec_rnd2:
    CC_TR_DBL_RND
    subs x16, x16, #1
    b.ne .Lcp_dec_rnd2
    CC_TR_XOR_OUT
    b .Lcp_dec_stitch_loop

.Lcp_dec_stitch_tail:
    stp x6, x7, [x25, #16]
    str x8, [x25, #32]
    cbz x28, .Lcp_st_done
    mov x0, x25
    mov x1, x26
    mov x2, x28
    bl pe_poly_update_padded
    mov x0, x23
    mov w1, w21
    mov x2, x24
    mov x3, x26
    mov x4, x27
    mov x5, x28
    bl pe_chacha20_xor

.Lcp_st_done:
    ldp d14, d15, [sp, #144]
    ldp d12, d13, [sp, #128]
    ldp d10, d11, [sp, #112]
    ldp d8,  d9,  [sp, #96]
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #224
    ret

// pe_chacha_poly_raw(x0=key32, x1=nonce12, x2=aad, x3=aad_len,
//                    [sp+0]=in, [sp+8]=in_len, [sp+16]=out, [sp+24]=tag16, [sp+32]=is_dec) -> x0=in_len or -1
// Clobbers x0..x14, x16, x17, v0..v28, v30 (preserves x19..x28).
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
    // Decrypt: stitched Poly1305 + ChaCha20 for >= 512B (clears out on bad tag, #675)
    cmp x28, #512
    b.lo 20f
    mov x0, x23
    mov x1, x24
    ldr x2, [x29, #224 + 0]
    ldr x3, [x29, #224 + 16]
    mov x4, x28
    add x5, sp, #128
    bl pe_chacha_poly_stitch_dec
    b .Lcp_lens
20: add x0, sp, #128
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
    // Tag mismatch: always clear output buffer to match AES-GCM (#850)
    ldr x0, [x29, #224 + 16]
    mov w1, #0
    mov x2, x28
    bl pe_memset
    mov x0, #-1
    b .Lcp_done
1:  cmp x28, #512
    b.hs 3f                     // already decrypted by pe_chacha_poly_stitch_dec
    mov x0, x23
    mov w1, #1
    mov x2, x24
    ldr x3, [x29, #224 + 0]
    ldr x4, [x29, #224 + 16]
    mov x5, x28
    bl pe_chacha20_xor
3:  mov x0, x28

.Lcp_done:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #224
    ret

// ============================================================================
// 5. RC4-128 (Opt-in legacy SSL 2.0 / SSL 3.0 / TLS 1.0)
// ============================================================================
// pe_rc4_init(x0=ctx260, x1=key, x2=klen) -> initializes ctx260 (clobbers x3..x8)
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

// pe_rc4_crypt(x0=ctx260, x1=in, x2=out, x3=len) -> writes out, updates ctx260 (clobbers x4..x10)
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
// Shared AEAD validation & tag-placement helper (#806; keeps GCM and ChaCha20 decoupled for section stripping)
// pe_aead_prep(x10=expected_key_len, x19=args, x24=is_dec) -> x0=0 ok (x10=tag_ptr, x11=crypt_len, x27=in, x28=out), -1 err (clobbers x0, x9..x11, x25..x28)
pe_aead_prep:
    ldr x9, [x19, #8]
    cmp x9, x10
    b.ne 9f
    ldr x9, [x19, #24]
    cmp x9, #12
    b.ne 9f
    ldr x25, [x19, #56]         // in_len
    ldr x26, [x19, #72]         // out_cap
    ldr x27, [x19, #48]         // in_ptr
    ldr x28, [x19, #64]         // out_ptr
    cbnz x24, 1f
    add x9, x25, #16
    cmp x26, x9
    b.lo 9f
    add x10, x28, x25           // tag_ptr
    mov x11, x25                // crypt_len = in_len
    mov x0, #0
    ret
1:  cmp x25, #16
    b.lo 9f
    sub x11, x25, #16           // crypt_len = in_len - 16
    cmp x26, x11
    b.lo 9f
    add x10, x27, x11           // tag_ptr
    mov x0, #0
    ret
9:  mov x0, #-1
    ret

.Lpe_op_aes128_gcm_enc:
    mov x23, #0                 // is256=0
    mov x24, #0                 // is_dec=0
    b .Lpe_gcm_common
.Lpe_op_aes128_gcm_dec:
    mov x23, #0
    mov x24, #1
    b .Lpe_gcm_common
.Lpe_op_aes256_gcm_enc:
    mov x23, #1
    mov x24, #0
    b .Lpe_gcm_common
.Lpe_op_aes256_gcm_dec:
    mov x23, #1
    mov x24, #1

.Lpe_gcm_common:
    mov x10, #16
    mov x11, #32
    cmp x23, #0
    csel x10, x11, x10, ne
    bl pe_aead_prep
    cbnz x0, .Lpe_ret_neg1
    sub sp, sp, #48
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
    mov x10, #32
    bl pe_aead_prep
    cbnz x0, .Lpe_ret_neg1
    sub sp, sp, #48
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
    add x0, x0, #16             // encrypt returns ct_len + 16
    b .Lpe_ret
