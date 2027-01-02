// compiler/backend/arm64/prod_ext/extras.s
// 100% Pure ARM64 Assembly: UUID generation/parsing, byte/bit helpers,
// calendar conversion and extra encodings. No libc, no relocations.
//
// ABI (see entry.s):
//   x19 = args_ptr, x20 = alloc, x21 = bss, x22 = os_flag
// Handlers return x0 and branch to .Lpe_ret.

// ============================================================================
// Realtime clock: pe_realtime_ms() -> x0 = milliseconds since the Unix epoch
// ============================================================================
pe_realtime_ms:
    sub sp, sp, #16                 // {seconds, nanoseconds or microseconds}
    stp xzr, xzr, [sp]
    cmp x22, #3
    b.hs 4f
    mov x11, #1000
    cmp x22, #1
    b.eq 2f
    mov x0, #0                      // CLOCK_REALTIME on Linux and FreeBSD
    mov x1, sp
    mov x8, #113                    // Linux clock_gettime
    cbz x22, 1f
    mov x8, #232                    // FreeBSD clock_gettime
1:  svc #0
    ldp x9, x10, [sp]
    udiv x10, x10, x11
    b 3f
2:  mov x0, sp                      // Darwin gettimeofday(&tv, NULL, NULL)
    mov x1, #0
    mov x2, #0
    mov x16, #116
    svc #0x80
    mov x11, #1000
    ldr x9, [sp]
    ldr w10, [sp, #8]
3:  udiv x10, x10, x11
    madd x0, x9, x11, x10           // zero if the clock failed
    add sp, sp, #16
    ret
4:  mov x0, #0
    add sp, sp, #16
    ret

// ============================================================================
// UUID helpers
// ============================================================================
// pe_uuid_format(x0=bytes16, x1=dst37) -> x0=dst
pe_uuid_format:
    adr x8, .Lpe_hex_tbl
    mov x2, x1
    mov x3, #0

    mov x4, #0

1:  ldrb w5, [x0, x3]
    lsr w6, w5, #4
    and w5, w5, #15
    ldrb w6, [x8, x6]
    ldrb w5, [x8, x5]
    strb w6, [x1, x4]
    add x7, x4, #1
    strb w5, [x1, x7]
    add x4, x7, #1
    cmp x3, #3
    b.eq 2f
    cmp x3, #5
    b.eq 2f
    cmp x3, #7
    b.eq 2f
    cmp x3, #9
    b.ne 3f
2:  mov w5, #'-'
    strb w5, [x1, x4]
    add x4, x4, #1
3:  add x3, x3, #1
    cmp x3, #16
    b.lo 1b
    strb wzr, [x1, x4]
    mov x0, x2
    ret

// pe_uuid_parse(x0=str, x1=out16) -> w0 = 1 valid / 0 invalid
pe_uuid_parse:
    cbz x0, .Lup_bad
    mov x2, #0

1:  ldrb w3, [x0, x2]
    cbz w3, 2f
    add x2, x2, #1
    cmp x2, #36
    b.hi .Lup_bad
    b 1b
2:  cmp x2, #36
    b.ne .Lup_bad
    mov x3, #0

    mov x4, #0

    mov x5, #0

    mov x6, #0

3:  cmp x3, #36
    b.hs .Lup_done
    cmp x3, #8
    b.eq .Lup_hyph
    cmp x3, #13
    b.eq .Lup_hyph
    cmp x3, #18
    b.eq .Lup_hyph
    cmp x3, #23
    b.eq .Lup_hyph
    b .Lup_nib
.Lup_hyph:
    ldrb w7, [x0, x3]
    cmp w7, #'-'
    b.ne .Lup_bad
    add x3, x3, #1
    b 3b
.Lup_nib:
    ldrb w7, [x0, x3]
    sub w8, w7, #'0'
    cmp w8, #9
    b.ls 4f
    orr w8, w7, #0x20
    sub w8, w8, #'a'
    cmp w8, #5
    b.hi .Lup_bad
    add w8, w8, #10
4:  tst x5, #1
    b.ne 5f
    lsl w6, w8, #4
    b 6f
5:  orr w6, w6, w8
    strb w6, [x1, x4]
    add x4, x4, #1
6:  add x5, x5, #1
    add x3, x3, #1
    b 3b
.Lup_done:
    cmp x4, #16
    cset w0, eq
    ret
.Lup_bad:
    mov w0, #0
    ret

// pe_uuid_empty() -> x0 = allocated ""
pe_uuid_empty:
    stp x29, x30, [sp, #-16]!
    mov x0, #1

    blr x20
    cbz x0, 1f
    strb wzr, [x0]
1:  ldp x29, x30, [sp], #16
    ret

// ============================================================================
// Op 47: uuid.v4() -> str
// ============================================================================
.Lpe_op_uuid_v4:
    sub sp, sp, #48
    mov x0, sp
    mov x1, #16

    bl pe_getrandom
    ldrb w9, [sp, #6]
    and w9, w9, #0x0f
    orr w9, w9, #0x40
    strb w9, [sp, #6]
    ldrb w9, [sp, #8]
    and w9, w9, #0x3f
    orr w9, w9, #0x80
    strb w9, [sp, #8]
    mov x0, #37

    blr x20
    cbz x0, 9f
    mov x1, x0
    mov x0, sp
    bl pe_uuid_format
    add sp, sp, #48
    b .Lpe_ret
9:  add sp, sp, #48
    b .Lpe_ret_neg1

// ============================================================================
// Op 48: uuid.v7() -> str
// ============================================================================
.Lpe_op_uuid_v7:
    sub sp, sp, #48
    bl pe_realtime_ms
    ldr x9, [x21, #2560]
    ldr x10, [x21, #2568]
    cmp x0, x9
    b.hi 1f
    mov x0, x9
    add x10, x10, #1
    cmp x10, #4096
    b.lo 2f
    mov x10, #0

    add x0, x0, #1
    b 2f
1:  mov x10, #0
2:  str x0, [x21, #2560]
    str x10, [x21, #2568]
    mov x11, x0
    lsr x12, x11, #40
    strb w12, [sp, #0]
    lsr x12, x11, #32
    strb w12, [sp, #1]
    lsr x12, x11, #24
    strb w12, [sp, #2]
    lsr x12, x11, #16
    strb w12, [sp, #3]
    lsr x12, x11, #8
    strb w12, [sp, #4]
    strb w11, [sp, #5]
    lsr x12, x10, #8
    and x12, x12, #15
    orr x12, x12, #0x70
    strb w12, [sp, #6]
    strb w10, [sp, #7]
    add x0, sp, #8
    mov x1, #8

    bl pe_getrandom
    ldrb w9, [sp, #8]
    and w9, w9, #0x3f
    orr w9, w9, #0x80
    strb w9, [sp, #8]
    mov x0, #37

    blr x20
    cbz x0, 9f
    mov x1, x0
    mov x0, sp
    bl pe_uuid_format
    add sp, sp, #48
    b .Lpe_ret
9:  add sp, sp, #48
    b .Lpe_ret_neg1

// ============================================================================
// Op 49: uuid.nil() -> str
// ============================================================================
.Lpe_op_uuid_nil:
    sub sp, sp, #32
    stp xzr, xzr, [sp]
    mov x0, #37

    blr x20
    cbz x0, 9f
    mov x1, x0
    mov x0, sp
    bl pe_uuid_format
    add sp, sp, #32
    b .Lpe_ret
9:  add sp, sp, #32
    b .Lpe_ret_neg1

// ============================================================================
// Op 50: uuid.isValid(s) -> bool
// ============================================================================
.Lpe_op_uuid_isvalid:
    sub sp, sp, #32
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_uuid_parse
    uxtb w0, w0
    add sp, sp, #32
    b .Lpe_ret

// ============================================================================
// Op 51: uuid.version(s) -> i64
// ============================================================================
.Lpe_op_uuid_version:
    sub sp, sp, #32
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_uuid_parse
    cbz w0, 9f
    ldrb w9, [sp, #6]
    lsr w0, w9, #4
    add sp, sp, #32
    b .Lpe_ret
9:  mov x0, #-1
    add sp, sp, #32
    b .Lpe_ret

// ============================================================================
// Op 52: uuid.variant(s) -> i64
// ============================================================================
.Lpe_op_uuid_variant:
    sub sp, sp, #32
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_uuid_parse
    cbz w0, 9f
    ldrb w9, [sp, #8]
    tbnz w9, #7, 1f
    mov x0, #0

    add sp, sp, #32
    b .Lpe_ret
1:  and w10, w9, #0xc0
    cmp w10, #0x80
    b.eq 2f
    and w10, w9, #0xe0
    cmp w10, #0xc0
    b.eq 3f
    mov x0, #3

    add sp, sp, #32
    b .Lpe_ret
2:  mov x0, #1
    add sp, sp, #32
    b .Lpe_ret
3:  mov x0, #2
    add sp, sp, #32
    b .Lpe_ret
9:  mov x0, #-1
    add sp, sp, #32
    b .Lpe_ret

// ============================================================================
// Op 53/54: uuid.v3(ns,name) [MD5] / uuid.v5(ns,name) [SHA-1]
// stack: [0..15]=ns, [16]=name len, [24]=msg ptr, [32..51]=digest, [56]=isV5
// ============================================================================
.Lpe_op_uuid_v3:
    mov w23, #0
    b .Luv35_common
.Lpe_op_uuid_v5:
    mov w23, #1
.Luv35_common:
    sub sp, sp, #80
    str w23, [sp, #56]
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_uuid_parse
    cbz w0, .Luv35_bad
    ldr x23, [x19, #16]
    mov x0, x23
    bl pe_strlen
    str x0, [sp, #16]
    add x0, x0, #17
    blr x20
    cbz x0, .Luv35_bad
    str x0, [sp, #24]
    mov x1, sp
    mov x2, #16

    bl pe_memcpy
    ldr x0, [sp, #24]
    add x0, x0, #16
    mov x1, x23
    ldr x2, [sp, #16]
    bl pe_memcpy
    ldr w9, [sp, #56]
    ldr x0, [sp, #24]
    ldr x1, [sp, #16]
    add x1, x1, #16
    add x2, sp, #32
    cbnz w9, .Luv35_sha
    bl pe_md5_raw
    ldrb w9, [sp, #32 + 6]
    and w9, w9, #0x0f
    orr w9, w9, #0x30
    strb w9, [sp, #32 + 6]
    b .Luv35_patch
.Luv35_sha:
    bl pe_sha1_raw
    ldrb w9, [sp, #32 + 6]
    and w9, w9, #0x0f
    mov w10, #0x50
    orr w9, w9, w10
    strb w9, [sp, #32 + 6]
.Luv35_patch:
    ldrb w9, [sp, #32 + 8]
    and w9, w9, #0x3f
    orr w9, w9, #0x80
    strb w9, [sp, #32 + 8]
    mov x0, #37

    blr x20
    cbz x0, .Luv35_bad
    mov x1, x0
    add x0, sp, #32
    bl pe_uuid_format
    add sp, sp, #80
    b .Lpe_ret
.Luv35_bad:
    add sp, sp, #80
    bl pe_uuid_empty
    b .Lpe_ret

// ============================================================================
// Op 55: uuid.toBytes(s, out) -> i64
// ============================================================================
.Lpe_op_uuid_tobytes:
    sub sp, sp, #32
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_uuid_parse
    cbz w0, .Luvtb_bad
    ldr x2, [x19, #24]
    cmp x2, #16
    b.lo .Luvtb_small
    ldr x0, [x19, #16]
    mov x1, sp
    mov x2, #16

    bl pe_memcpy
    mov x0, #16

    add sp, sp, #32
    b .Lpe_ret
.Luvtb_bad:
    mov x0, #-1
    add sp, sp, #32
    b .Lpe_ret
.Luvtb_small:
    mov x0, #-2
    add sp, sp, #32
    b .Lpe_ret

// ============================================================================
// Op 56: uuid.fromBytes(buf) -> str
// ============================================================================
.Lpe_op_uuid_frombytes:
    ldr x9, [x19, #8]
    cmp x9, #16
    b.hs .Luvfb_ok
    bl pe_uuid_empty
    b .Lpe_ret
.Luvfb_ok:
    sub sp, sp, #16
    mov x0, #37

    blr x20
    cbz x0, 9f
    mov x1, x0
    ldr x0, [x19, #0]
    bl pe_uuid_format
    add sp, sp, #16
    b .Lpe_ret
9:  add sp, sp, #16
    b .Lpe_ret_neg1

// ============================================================================
// Op 61/62: crypto.hmacSha1(key, data) / crypto.hmacMd5(key, data) -> hex
// ============================================================================
.Lpe_op_hmac_sha1:
    sub sp, sp, #48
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
    bl pe_hmac_sha1_raw
    mov x0, sp
    mov x1, #20

    bl pe_bytes_to_hex
    add sp, sp, #48
    b .Lpe_ret

.Lpe_op_hmac_md5:
    sub sp, sp, #48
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
    bl pe_hmac_md5_raw
    mov x0, sp
    mov x1, #16

    bl pe_bytes_to_hex
    add sp, sp, #48
    b .Lpe_ret

// ============================================================================
// Op 60: crypto.pbkdf2Sha256(password, salt, iterations, dkLen) -> hex
// stack: [0..31]=U, [32..63]=T, [80]=salt ptr, [112]=msg ptr, [136]=n,
//        [160..191]=U2
// ============================================================================
.Lpe_op_pbkdf2:
    ldr x9, [x19, #32]
    cmp x9, #1
    b.lt .Lpb_bad0
    ldr x10, [x19, #48]
    cmp x10, #1
    b.lt .Lpb_bad0
    cmp x10, #256
    b.hi .Lpb_bad0
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    sub sp, sp, #224
    mov x11, x19
    ldr x19, [x11, #0]              // password ptr
    ldr x9, [x11, #16]
    str x9, [sp, #80]               // salt ptr
    ldr x9, [x11, #32]
    str x9, [sp, #104]              // iterations
    ldr x23, [x11, #48]             // dkLen
    mov x0, x19
    bl pe_strlen
    str x0, [sp, #96]               // password len
    ldr x0, [sp, #80]
    bl pe_strlen
    mov x25, x0                     // salt len
    add x0, x25, #5
    blr x20
    cbz x0, .Lpb_bad
    mov x12, x0
    str x12, [sp, #112]             // msg ptr
    mov x0, x12
    ldr x1, [sp, #80]
    mov x2, x25
    bl pe_memcpy
    add x0, x23, #1
    blr x20
    cbz x0, .Lpb_bad
    mov x24, x0                     // out
    mov x26, #0                     // produced
    mov x27, #1                     // block index
.Lpb_block:
    cmp x26, x23
    b.hs .Lpb_done
    ldr x12, [sp, #112]
    add x12, x12, x25
    rev w13, w27
    str w13, [x12]
    mov x0, x19
    ldr x1, [sp, #96]
    ldr x2, [sp, #112]
    add x3, x25, #4
    mov x4, sp
    bl pe_hmac_sha256_raw
    add x0, sp, #32
    mov x1, sp
    mov x2, #32

    bl pe_memcpy
    mov x28, #1

.Lpb_inner:
    ldr x9, [sp, #104]
    cmp x28, x9
    b.hs .Lpb_xor
    mov x0, x19
    ldr x1, [sp, #96]
    mov x2, sp
    mov x3, #32

    add x4, sp, #160
    bl pe_hmac_sha256_raw
    ldr x5, [sp, #160]
    ldr x6, [sp, #32]
    eor x6, x6, x5
    str x6, [sp, #32]
    ldr x5, [sp, #168]
    ldr x6, [sp, #40]
    eor x6, x6, x5
    str x6, [sp, #40]
    ldr x5, [sp, #176]
    ldr x6, [sp, #48]
    eor x6, x6, x5
    str x6, [sp, #48]
    ldr x5, [sp, #184]
    ldr x6, [sp, #56]
    eor x6, x6, x5
    str x6, [sp, #56]
    ldr x5, [sp, #160]
    str x5, [sp, #0]
    ldr x5, [sp, #168]
    str x5, [sp, #8]
    ldr x5, [sp, #176]
    str x5, [sp, #16]
    ldr x5, [sp, #184]
    str x5, [sp, #24]
    add x28, x28, #1
    b .Lpb_inner
.Lpb_xor:
    sub x9, x23, x26
    cmp x9, #32
    mov x10, #32

    csel x9, x10, x9, hi
    add x0, x24, x26
    add x1, sp, #32
    mov x2, x9
    str x9, [sp, #136]
    bl pe_memcpy
    ldr x9, [sp, #136]
    add x26, x26, x9
    add x27, x27, #1
    b .Lpb_block
.Lpb_done:
    mov x0, x24
    mov x1, x23
    bl pe_bytes_to_hex
    add sp, sp, #224
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    b .Lpe_ret
.Lpb_bad:
    add sp, sp, #224
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
.Lpb_bad0:
    bl pe_uuid_empty
    b .Lpe_ret

// ============================================================================
// Ops 63..68: AES-CTR (keystream XOR) and AES-CBC with PKCS#7 padding.
// ============================================================================
// pe_ctr_add(x0=ctr16, x1=n): add n (0..255) to a 128-bit big-endian counter
pe_ctr_add:
    mov x2, #15

1:  ldrb w3, [x0, x2]
    add w3, w3, w1
    strb w3, [x0, x2]
    lsr w1, w3, #8
    cbz w1, 2f
    sub x2, x2, #1
    tbnz x2, #63, 2f
    b 1b
2:  ret

// pe_aes_ctr_apply(x0=key, x1=is256, x2=iv16, x3=in, x4=out, x5=len) -> x0=len
pe_aes_ctr_apply:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    sub sp, sp, #320
    // [sp+0..239]=rk, [sp+240..255]=ctr, [256..303]=c1..c3, [304..319]=keystream
    mov x19, x0
    mov x20, x1
    mov x27, x2
    mov x28, x3
    mov x23, x4
    mov x24, x5
    mov x26, x5
    add x1, sp, #0
    mov x2, x20
    bl pe_aes_keyexp
    mov x21, x27
    mov x22, x28
    mov x25, #10

    cbz x20, 1f
    mov x25, #14

1:  add x0, sp, #240
    mov x1, x21
    mov x2, #16

    bl pe_memcpy
.Lctr4_loop:
    cmp x24, #64
    b.lo .Lctr1_loop
    add x0, sp, #256
    add x1, sp, #240
    mov x2, #16

    bl pe_memcpy
    add x0, sp, #256
    mov x1, #1

    bl pe_ctr_add
    add x0, sp, #272
    add x1, sp, #256
    mov x2, #16

    bl pe_memcpy
    add x0, sp, #272
    mov x1, #1

    bl pe_ctr_add
    add x0, sp, #288
    add x1, sp, #272
    mov x2, #16

    bl pe_memcpy
    add x0, sp, #288
    mov x1, #1

    bl pe_ctr_add
    add x9, sp, #240
    ldr q0, [x9]
    add x0, sp, #240
    mov x1, #4

    bl pe_ctr_add
    add x9, sp, #256
    ldr q1, [x9]
    add x9, sp, #272
    ldp q2, q3, [x9]
    add x0, sp, #0
    mov x1, x25
    bl pe_aes_enc4
    ldp q4, q5, [x22], #32
    eor v0.16b, v0.16b, v4.16b
    eor v1.16b, v1.16b, v5.16b
    stp q0, q1, [x23], #32
    ldp q4, q5, [x22], #32
    eor v2.16b, v2.16b, v4.16b
    eor v3.16b, v3.16b, v5.16b
    stp q2, q3, [x23], #32
    sub x24, x24, #64
    b .Lctr4_loop
.Lctr1_loop:
    cbz x24, .Lctr_done
    add x9, sp, #240
    ldp q0, q1, [x9]
    add x0, sp, #0
    mov x1, x25
    bl pe_aes_enc1
    add x9, sp, #304
    str q0, [x9]
    mov x9, #16

    cmp x24, x9
    csel x9, x9, x24, hi
    mov x10, #0

3:  ldrb w11, [x22, x10]
    add x12, sp, #304
    ldrb w12, [x12, x10]
    eor w11, w11, w12
    strb w11, [x23, x10]
    add x10, x10, #1
    cmp x10, x9
    b.lo 3b
    add x22, x22, x9
    add x23, x23, x9
    sub x24, x24, x9
    cmp x9, #16
    b.ne .Lctr_done
    add x0, sp, #240
    mov x1, #1

    bl pe_ctr_add
    b .Lctr1_loop
.Lctr_done:
    mov x0, x26
    add sp, sp, #320
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// pe_aes_cbc_apply(x0=key, x1=is256, x2=iv16, x3=in, x4=out, x5=inlen, x6=outcap, x7=is_dec) -> x0
pe_aes_cbc_apply:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    sub sp, sp, #64
    // [sp+0..15]=ivcopy, [16..31]=padblk, [32]=inlen, [40]=outcap,
    // [48]=outlen, [56]=full
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    str x5, [sp, #32]
    str x6, [sp, #40]
    cbnz x7, .Lacbc_dec
    mov x9, #16

    and x10, x5, #15
    sub x9, x9, x10
    add x11, x5, x9
    ldr x12, [sp, #40]
    cmp x12, x11
    b.lo .Lacbc_fail
    str x11, [sp, #48]
    and x13, x5, #0xfffffffffffffff0
    str x13, [sp, #56]
    cbz x13, .Lacbc_pad
    mov x0, sp
    mov x1, x21
    mov x2, #16

    bl pe_memcpy
    mov x0, x19
    mov x1, x20
    mov x2, sp
    mov x3, x22
    mov x4, x23
    ldr x5, [sp, #56]
    mov x6, #0

    bl pe_aes_cbc
.Lacbc_pad:
    ldr x8, [sp, #32]
    ldr x9, [sp, #56]
    sub x10, x8, x9
    mov x11, #16

    sub x11, x11, x10
    add x0, sp, #16
    mov w1, w11
    mov x2, #16

    bl pe_memset
    add x0, sp, #16
    add x1, x22, x9
    mov x2, x10
    bl pe_memcpy
    ldr x9, [sp, #56]
    cbz x9, .Lacbc_pad_iv0
    mov x0, sp
    add x1, x23, x9
    sub x1, x1, #16
    mov x2, #16

    bl pe_memcpy
    b .Lacbc_pad_enc
.Lacbc_pad_iv0:
    mov x0, sp
    mov x1, x21
    mov x2, #16

    bl pe_memcpy
.Lacbc_pad_enc:
    mov x0, x19
    mov x1, x20
    mov x2, sp
    add x3, sp, #16
    mov x4, x23
    ldr x9, [sp, #56]
    add x4, x4, x9
    mov x5, #16

    mov x6, #0

    bl pe_aes_cbc
    ldr x0, [sp, #48]
    b .Lacbc_ret
.Lacbc_dec:
    ldr x8, [sp, #32]
    cmp x8, #16
    b.lo .Lacbc_fail
    tst x8, #15
    b.ne .Lacbc_fail
    ldr x9, [sp, #40]
    cmp x9, x8
    b.lo .Lacbc_fail
    mov x0, sp
    mov x1, x21
    mov x2, #16

    bl pe_memcpy
    mov x0, x19
    mov x1, x20
    mov x2, sp
    mov x3, x22
    mov x4, x23
    ldr x5, [sp, #32]
    mov x6, #1

    bl pe_aes_cbc
    ldr x8, [sp, #32]
    sub x9, x8, #1
    ldrb w10, [x23, x9]
    cmp w10, #1
    b.lo .Lacbc_fail
    cmp w10, #16
    b.hi .Lacbc_fail
    mov x11, #0

.Lacbc_padv:
    cmp x11, x10
    b.hs .Lacbc_padok
    sub x12, x8, x10
    add x12, x12, x11
    ldrb w13, [x23, x12]
    cmp w13, w10
    b.ne .Lacbc_fail
    add x11, x11, #1
    b .Lacbc_padv
.Lacbc_padok:
    sub x0, x8, x10
    b .Lacbc_ret
.Lacbc_fail:
    mov x0, #-1
.Lacbc_ret:
    add sp, sp, #64
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ---- Op handlers ----
.Lpe_op_aes128_ctr_xor:
    bl pe_need_aes
    mov w9, #0
    b .Lpe_aes_ctr_common
.Lpe_op_aes256_ctr_xor:
    bl pe_need_aes
    mov w9, #1
.Lpe_aes_ctr_common:
    mov x10, #16

    cbz w9, 1f
    mov x10, #32

1:  ldr x11, [x19, #8]
    cmp x11, x10
    b.ne .Lpe_ret_neg1
    ldr x11, [x19, #24]
    cmp x11, #16
    b.ne .Lpe_ret_neg1
    ldr x12, [x19, #48]
    cmp x12, #0
    b.lt .Lpe_ret_neg1
    ldr x13, [x19, #40]
    cmp x12, x13
    b.hi .Lpe_ret_neg1
    ldr x13, [x19, #72]
    cmp x13, x12
    b.lo .Lpe_ret_neg1
    ldr x0, [x19, #0]
    mov x1, x9
    ldr x2, [x19, #16]
    ldr x3, [x19, #32]
    ldr x4, [x19, #64]
    mov x5, x12
    bl pe_aes_ctr_apply
    b .Lpe_ret

.Lpe_op_aes128_cbc_enc:
    bl pe_need_aes
    mov w8, #0
    mov w9, #0
    b .Lpe_aes_cbc_common
.Lpe_op_aes128_cbc_dec:
    bl pe_need_aes
    mov w8, #0
    mov w9, #1
    b .Lpe_aes_cbc_common
.Lpe_op_aes256_cbc_enc:
    bl pe_need_aes
    mov w8, #1
    mov w9, #0
    b .Lpe_aes_cbc_common
.Lpe_op_aes256_cbc_dec:
    bl pe_need_aes
    mov w8, #1
    mov w9, #1
.Lpe_aes_cbc_common:
    mov x10, #16

    cbz w8, 1f
    mov x10, #32

1:  ldr x11, [x19, #8]
    cmp x11, x10
    b.ne .Lpe_ret_neg1
    ldr x11, [x19, #24]
    cmp x11, #16
    b.ne .Lpe_ret_neg1
    ldr x12, [x19, #48]
    cmp x12, #0
    b.lt .Lpe_ret_neg1
    ldr x13, [x19, #40]
    cmp x12, x13
    b.hi .Lpe_ret_neg1
    ldr x0, [x19, #0]
    mov x1, x8
    ldr x2, [x19, #16]
    ldr x3, [x19, #32]
    ldr x4, [x19, #64]
    mov x5, x12
    ldr x6, [x19, #72]
    mov x7, x9
    bl pe_aes_cbc_apply
    b .Lpe_ret

// ============================================================================
// Ops 69..73: bytes.copy / fill / compare / equal / findByte
// ============================================================================
// Luma buffers are either the same or apart, so copying forwards is always right.
.Lpe_op_bytes_copy:
    ldp x0, x10, [x19, #0]
    ldp x1, x11, [x19, #16]
    ldr x2, [x19, #32]
    cmp x2, #0
    b.lt .Lpe_ret_neg1
    cmp x2, x10
    b.hi .Lpe_ret_neg1
    cmp x2, x11
    b.hi .Lpe_ret_neg1
    mov x12, x2
    subs x2, x2, #64
    b.lo 2f
    cmp x2, #192
    b.lo 1f
    ldp q0, q1, [x1]            // start at a cache line of the destination
    ldp q2, q3, [x1, #32]
    stp q0, q1, [x0]
    stp q2, q3, [x0, #32]
    and x3, x0, #63
    sub x3, x3, #64
    sub x0, x0, x3
    sub x1, x1, x3
    add x2, x2, x3
    // Without the non-temporal hint, copies of 256 KB and more were up to 35% slower in some runs.
1:  ldnp q0, q1, [x1]
    ldnp q2, q3, [x1, #32]
    add x1, x1, #64
    stnp q0, q1, [x0]
    stnp q2, q3, [x0, #32]
    add x0, x0, #64
    subs x2, x2, #64
    b.hs 1b
2:  add x2, x2, #64
3:  subs x2, x2, #16
    b.lo 4f
    ldr q0, [x1], #16
    str q0, [x0], #16
    b 3b
4:  tbz x2, #3, 41f             // the low four bits still hold the rest
    ldr x3, [x1], #8
    str x3, [x0], #8
41: tbz x2, #2, 42f
    ldr w3, [x1], #4
    str w3, [x0], #4
42: tbz x2, #1, 43f
    ldrh w3, [x1], #2
    strh w3, [x0], #2
43: tbz x2, #0, 9f
    ldrb w3, [x1]
    strb w3, [x0]
9:  mov x0, x12
    b .Lpe_ret

.Lpe_op_bytes_fill:
    ldp x0, x10, [x19, #0]
    ldr x1, [x19, #16]
    ldr x2, [x19, #32]
    cmp x2, #0
    b.lt .Lpe_ret_neg1
    cmp x2, x10
    b.hi .Lpe_ret_neg1
    mov x12, x2
    dup v0.16b, w1
    subs x2, x2, #64
    b.lo 2f
1:  stp q0, q0, [x0]
    stp q0, q0, [x0, #32]
    add x0, x0, #64
    subs x2, x2, #64
    b.hs 1b
2:  adds x2, x2, #64
    b.eq 4f
3:  strb w1, [x0], #1
    subs x2, x2, #1
    b.ne 3b
4:  mov x0, x12
    b .Lpe_ret

.Lpe_op_bytes_compare:
    ldp x11, x9, [x19, #0]
    ldp x12, x10, [x19, #16]
    cmp x9, x10
    csel x13, x9, x10, lo
    cmp x13, #0
    b.le 5f
    // 128B unrolled NEON compare (strictly bounds-safe)
10: subs x13, x13, #128
    b.lo 11f
    ldp q0, q1, [x11]
    ldp q2, q3, [x11, #32]
    ldp q16, q17, [x11, #64]
    ldp q18, q19, [x11, #96]
    ldp q4, q5, [x12]
    ldp q6, q7, [x12, #32]
    ldp q20, q21, [x12, #64]
    ldp q22, q23, [x12, #96]
    cmeq v0.16b, v0.16b, v4.16b
    cmeq v1.16b, v1.16b, v5.16b
    cmeq v2.16b, v2.16b, v6.16b
    cmeq v3.16b, v3.16b, v7.16b
    cmeq v16.16b, v16.16b, v20.16b
    cmeq v17.16b, v17.16b, v21.16b
    cmeq v18.16b, v18.16b, v22.16b
    cmeq v19.16b, v19.16b, v23.16b
    and v0.16b, v0.16b, v1.16b
    and v2.16b, v2.16b, v3.16b
    and v16.16b, v16.16b, v17.16b
    and v18.16b, v18.16b, v19.16b
    and v0.16b, v0.16b, v2.16b
    and v16.16b, v16.16b, v18.16b
    and v0.16b, v0.16b, v16.16b
    uminv b0, v0.16b
    fmov w14, s0
    cmp w14, #0xff
    b.ne 11f
    add x11, x11, #128
    add x12, x12, #128
    b 10b
11: add x13, x13, #128
1:  subs x13, x13, #16
    b.lo 2f
    ldr q0, [x11], #16
    ldr q1, [x12], #16
    cmeq v0.16b, v0.16b, v1.16b
    shrn v0.8b, v0.8h, #4
    fmov x14, d0
    cmn x14, #1
    b.eq 1b
    mvn x14, x14                // four bits for each byte; find the first difference
    rbit x14, x14
    clz x14, x14
    lsr x14, x14, #2
    sub x14, x14, #16
    ldrb w0, [x11, x14]
    ldrb w1, [x12, x14]
    b 4f
2:  add x13, x13, #16
3:  cbz x13, 5f
    ldrb w0, [x11], #1
    ldrb w1, [x12], #1
    sub x13, x13, #1
    cmp w0, w1
    b.eq 3b
4:  cmp w0, w1
    b 6f
5:  cmp x9, x10
6:  cset x0, hi
    csinv x0, x0, xzr, hs
    b .Lpe_ret

// Reads both inputs to the end, so the time depends only on their length.
.Lpe_op_bytes_equal:
    ldp x0, x9, [x19, #0]
    ldp x1, x10, [x19, #16]
    cmp x9, x10
    b.ne 9f
    cmp x9, #0
    b.le 8f
    movi v16.16b, #0
    mov x11, #0
    // 128B unrolled NEON constant-time equality (no early exit, strictly bounds-safe)
10: subs x9, x9, #128
    b.lo 11f
    ldp q0, q1, [x0]
    ldp q2, q3, [x0, #32]
    ldp q17, q18, [x0, #64]
    ldp q19, q20, [x0, #96]
    add x0, x0, #128
    ldp q4, q5, [x1]
    ldp q6, q7, [x1, #32]
    ldp q21, q22, [x1, #64]
    ldp q23, q24, [x1, #96]
    add x1, x1, #128
    eor v0.16b, v0.16b, v4.16b
    eor v1.16b, v1.16b, v5.16b
    eor v2.16b, v2.16b, v6.16b
    eor v3.16b, v3.16b, v7.16b
    eor v17.16b, v17.16b, v21.16b
    eor v18.16b, v18.16b, v22.16b
    eor v19.16b, v19.16b, v23.16b
    eor v20.16b, v20.16b, v24.16b
    orr v0.16b, v0.16b, v1.16b
    orr v2.16b, v2.16b, v3.16b
    orr v17.16b, v17.16b, v18.16b
    orr v19.16b, v19.16b, v20.16b
    orr v0.16b, v0.16b, v2.16b
    orr v17.16b, v17.16b, v19.16b
    orr v0.16b, v0.16b, v17.16b
    orr v16.16b, v16.16b, v0.16b
    b 10b
11: add x9, x9, #128
1:  subs x9, x9, #16
    b.lo 2f
    ldr q0, [x0], #16
    ldr q1, [x1], #16
    eor v0.16b, v0.16b, v1.16b
    orr v16.16b, v16.16b, v0.16b
    b 1b
2:  adds x9, x9, #16
    b.eq 4f
3:  ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    eor w2, w2, w3
    orr w11, w11, w2
    subs x9, x9, #1
    b.ne 3b
4:  umaxv b16, v16.16b
    umov w2, v16.b[0]
    orr w11, w11, w2
    cmp w11, #0
    cset x0, eq
    b .Lpe_ret
8:  mov x0, #1
    b .Lpe_ret
9:  mov x0, #0
    b .Lpe_ret

.Lpe_op_bytes_findbyte:
    ldp x11, x9, [x19, #0]
    ldr x12, [x19, #16]
    ldr x10, [x19, #32]
    cmp x10, #0
    csel x10, x10, xzr, ge
    cmp x9, x10
    b.le 9f
    sub x9, x9, x10             // bytes left (> 0)
    dup v16.16b, w12
    and w12, w12, #0xff
    add x13, x11, x10
    // 128B unrolled NEON search (strictly bounds-safe)
1:  subs x9, x9, #128
    b.lo 2f
    ldp q0, q1, [x13]
    ldp q2, q3, [x13, #32]
    ldp q4, q5, [x13, #64]
    ldp q6, q7, [x13, #96]
    cmeq v0.16b, v0.16b, v16.16b
    cmeq v1.16b, v1.16b, v16.16b
    cmeq v2.16b, v2.16b, v16.16b
    cmeq v3.16b, v3.16b, v16.16b
    cmeq v4.16b, v4.16b, v16.16b
    cmeq v5.16b, v5.16b, v16.16b
    cmeq v6.16b, v6.16b, v16.16b
    cmeq v7.16b, v7.16b, v16.16b
    orr v0.16b, v0.16b, v1.16b
    orr v2.16b, v2.16b, v3.16b
    orr v4.16b, v4.16b, v5.16b
    orr v6.16b, v6.16b, v7.16b
    orr v0.16b, v0.16b, v2.16b
    orr v4.16b, v4.16b, v6.16b
    orr v0.16b, v0.16b, v4.16b
    umaxv b0, v0.16b
    fmov w14, s0
    cbnz w14, 2f
    add x13, x13, #128
    b 1b
2:  add x9, x9, #128
    // 16B NEON loop + O(1) first-match index extraction
21: subs x9, x9, #16
    b.lo 3f
    ldr q0, [x13]
    cmeq v0.16b, v0.16b, v16.16b
    shrn v0.8b, v0.8h, #4
    fmov x14, d0
    cbnz x14, 6f
    add x13, x13, #16
    b 21b
6:  rbit x14, x14
    clz x14, x14
    lsr x14, x14, #2
    add x13, x13, x14
    sub x0, x13, x11
    b .Lpe_ret
3:  adds x9, x9, #16
    b.eq 9f
4:  ldrb w14, [x13], #1
    cmp w14, w12
    b.eq 5f
    subs x9, x9, #1
    b.ne 4b
9:  mov x0, #-1
    b .Lpe_ret
5:  sub x0, x13, x11
    sub x0, x0, #1
    b .Lpe_ret

// ============================================================================
// Ops 74..82: bits.*  ProdArgs = { value, width, count }
// ============================================================================
.Lpe_op_bits_popcount:  mov w9, #0
    b .Lpe_bits_impl
.Lpe_op_bits_clz:       mov w9, #1
    b .Lpe_bits_impl
.Lpe_op_bits_ctz:       mov w9, #2
    b .Lpe_bits_impl
.Lpe_op_bits_width:     mov w9, #3
    b .Lpe_bits_impl
.Lpe_op_bits_rotl:      mov w9, #4
    b .Lpe_bits_impl
.Lpe_op_bits_rotr:      mov w9, #5
    b .Lpe_bits_impl
.Lpe_op_bits_bswap:     mov w9, #6
    b .Lpe_bits_impl
.Lpe_op_bits_bitreverse:mov w9, #7
    b .Lpe_bits_impl
.Lpe_op_bits_is_pow2:   mov w9, #8
.Lpe_bits_impl:
    ldr x10, [x19, #0]          // value
    ldr x11, [x19, #8]          // width
    ldr x12, [x19, #16]         // count
    mov x13, #-1
    cmp x11, #64
    b.eq 1f
    mov x14, #1

    lsl x14, x14, x11
    sub x14, x14, #1
    mov x13, x14
1:  and x10, x10, x13
    cbz w9, .Lbb_pop
    cmp w9, #1
    b.eq .Lbb_clz
    cmp w9, #2
    b.eq .Lbb_ctz
    cmp w9, #3
    b.eq .Lbb_width
    cmp w9, #4
    b.eq .Lbb_rotl
    cmp w9, #5
    b.eq .Lbb_rotr
    cmp w9, #6
    b.eq .Lbb_bswap
    cmp w9, #7
    b.eq .Lbb_bitrev
    cbz x10, .Lbb_zero
    sub x0, x10, #1
    tst x10, x0
    cset x0, eq
    b .Lpe_ret
.Lbb_pop:
    fmov d0, x10
    cnt v0.8b, v0.8b
    addv b0, v0.8b
    umov w0, v0.b[0]
    b .Lpe_ret
.Lbb_clz:
    cbz x10, .Lbb_zero_w
    clz x0, x10
    mov x14, #64

    sub x14, x14, x11
    sub x0, x0, x14
    b .Lpe_ret
.Lbb_zero_w:
    mov x0, x11
    b .Lpe_ret
.Lbb_zero:
    mov x0, #0

    b .Lpe_ret
.Lbb_ctz:
    cbz x10, .Lbb_zero_w
    rbit x0, x10
    clz x0, x0
    b .Lpe_ret
.Lbb_width:
    cbz x10, .Lbb_zero
    clz x0, x10
    mov x14, #64

    sub x0, x14, x0
    b .Lpe_ret
.Lbb_rotl:
    sdiv x15, x12, x11
    msub x14, x15, x11, x12
    cmp x14, #0
    b.ge 1f
    add x14, x14, x11
1:  cbz x14, .Lbb_retv
    sub x15, x11, x14
    lsl x0, x10, x14
    lsr x1, x10, x15
    orr x0, x0, x1
    and x0, x0, x13
    b .Lpe_ret
.Lbb_rotr:
    sdiv x15, x12, x11
    msub x14, x15, x11, x12
    cmp x14, #0
    b.ge 1f
    add x14, x14, x11
1:  cbz x14, .Lbb_retv
    sub x15, x11, x14
    lsr x0, x10, x14
    lsl x1, x10, x15
    orr x0, x0, x1
    and x0, x0, x13
    b .Lpe_ret
.Lbb_retv:
    mov x0, x10
    b .Lpe_ret
.Lbb_bswap:
    cmp x11, #8
    b.eq .Lbb_retv
    cmp x11, #16
    b.eq 1f
    cmp x11, #32
    b.eq 2f
    rev x0, x10
    b .Lpe_ret
1:  rev16 x0, x10
    and x0, x0, x13
    b .Lpe_ret
2:  rev w0, w10
    b .Lpe_ret
.Lbb_bitrev:
    rbit x0, x10
    mov x14, #64

    sub x14, x14, x11
    lsr x0, x0, x14
    b .Lpe_ret

// ============================================================================
// Ops 83..92: time.* calendar helpers (UTC, proleptic Gregorian)
// ============================================================================
// pe_days_from_civil(x0=y, x1=m, x2=d) -> x0 = days since 1970-01-01
pe_days_from_civil:
    mov x8, x0
    mov x9, x1
    mov x10, x2
    cmp x9, #2
    b.gt 1f
    sub x8, x8, #1
1:  mov x11, x8
    cmp x11, #0
    b.ge 2f
    sub x11, x11, #399
2:  mov x12, #400
    sdiv x11, x11, x12
    mov x13, #400

    mul x13, x11, x13
    sub x13, x8, x13
    mov x14, x9
    cmp x14, #2
    b.le 3f
    sub x14, x14, #3
    b 4f
3:  add x14, x14, #9
4:  mov x15, #153
    mul x14, x14, x15
    add x14, x14, #2
    mov x15, #5

    sdiv x14, x14, x15
    add x14, x14, x10
    sub x14, x14, #1
    mov x15, #365

    mul x0, x13, x15
    lsr x1, x13, #2
    add x0, x0, x1
    mov x1, #100

    udiv x2, x13, x1
    sub x0, x0, x2
    add x0, x0, x14
    movz x1, #0x3AB1
    movk x1, #0x2, lsl #16
    mul x2, x11, x1
    add x0, x0, x2
    movz x1, #0xFA6C
    movk x1, #0xA, lsl #16
    sub x0, x0, x1
    ret

// pe_civil_from_days(x0=days, x1=out[4]{y,m,d,doy})
pe_civil_from_days:
    mov x2, x0
    movz x3, #0xFA6C
    movk x3, #0xA, lsl #16
    add x2, x2, x3
    mov x4, x2
    cmp x4, #0
    b.ge 1f
    movz x5, #0x3AB0
    movk x5, #0x2, lsl #16
    sub x4, x4, x5
1:  movz x5, #0x3AB1
    movk x5, #0x2, lsl #16
    sdiv x4, x4, x5
    mul x5, x4, x5
    sub x6, x2, x5
    mov x7, #1460

    udiv x8, x6, x7
    sub x9, x6, x8
    mov x7, #36524

    udiv x8, x6, x7
    add x9, x9, x8
    movz x7, #0x3AB0
    movk x7, #0x2, lsl #16
    udiv x8, x6, x7
    sub x9, x9, x8
    mov x7, #365

    udiv x9, x9, x7
    mov x7, #400

    mul x10, x4, x7
    add x10, x10, x9
    mov x7, #365

    mul x11, x9, x7
    lsr x12, x9, #2
    add x11, x11, x12
    mov x7, #100

    udiv x12, x9, x7
    sub x11, x11, x12
    sub x11, x6, x11
    str x11, [x1, #24]
    add x12, x11, x11, lsl #2
    add x12, x12, #2
    mov x7, #153

    udiv x12, x12, x7
    mov x7, #153

    mul x13, x12, x7
    add x13, x13, #2
    mov x7, #5

    udiv x13, x13, x7
    sub x14, x11, x13
    add x14, x14, #1
    mov x15, x12
    cmp x15, #10
    b.lt 2f
    sub x15, x15, #9
    b 3f
2:  add x15, x15, #3
3:  cmp x15, #2
    b.gt 4f
    add x10, x10, #1
4:  str x10, [x1]
    str x15, [x1, #8]
    str x14, [x1, #16]
    ret

// pe_time_parts(x0=unixSec, x1=out[8]{y,m,d,h,min,s,wday,yday})
pe_time_parts:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    sub sp, sp, #48
    mov x19, x1
    movz x2, #0x5180
    movk x2, #0x1, lsl #16
    sdiv x3, x0, x2
    msub x4, x3, x2, x0
    cmp x4, #0
    b.ge 1f
    sub x3, x3, #1
    add x4, x4, x2
1:  str x3, [sp, #32]
    str x4, [sp, #40]
    mov x0, x3
    mov x1, sp
    bl pe_civil_from_days
    ldr x5, [sp, #0]
    str x5, [x19, #0]
    ldr x5, [sp, #8]
    str x5, [x19, #8]
    ldr x5, [sp, #16]
    str x5, [x19, #16]
    ldr x0, [sp, #0]
    mov x1, #1
    mov x2, #1
    bl pe_days_from_civil
    ldr x5, [sp, #32]
    sub x5, x5, x0
    str x5, [x19, #56]
    ldr x6, [sp, #40]
    mov x7, #3600

    udiv x8, x6, x7
    msub x9, x8, x7, x6
    str x8, [x19, #24]
    mov x7, #60

    udiv x8, x9, x7
    msub x10, x8, x7, x9
    str x8, [x19, #32]
    str x10, [x19, #40]
    ldr x6, [sp, #32]
    add x6, x6, #4
    mov x7, #7

    sdiv x8, x6, x7
    msub x9, x8, x7, x6
    cmp x9, #0
    b.ge 2f
    add x9, x9, #7
2:  str x9, [x19, #48]
    add sp, sp, #48
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

.Lpe_op_time_year:
    sub sp, sp, #80
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_time_parts
    ldr x0, [sp, #0]
    add sp, sp, #80
    b .Lpe_ret
.Lpe_op_time_month:
    sub sp, sp, #80
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_time_parts
    ldr x0, [sp, #8]
    add sp, sp, #80
    b .Lpe_ret
.Lpe_op_time_day:
    sub sp, sp, #80
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_time_parts
    ldr x0, [sp, #16]
    add sp, sp, #80
    b .Lpe_ret
.Lpe_op_time_hour:
    sub sp, sp, #80
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_time_parts
    ldr x0, [sp, #24]
    add sp, sp, #80
    b .Lpe_ret
.Lpe_op_time_minute:
    sub sp, sp, #80
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_time_parts
    ldr x0, [sp, #32]
    add sp, sp, #80
    b .Lpe_ret
.Lpe_op_time_second:
    sub sp, sp, #80
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_time_parts
    ldr x0, [sp, #40]
    add sp, sp, #80
    b .Lpe_ret
.Lpe_op_time_weekday:
    sub sp, sp, #80
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_time_parts
    ldr x0, [sp, #48]
    add sp, sp, #80
    b .Lpe_ret
.Lpe_op_time_yearday:
    sub sp, sp, #80
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_time_parts
    ldr x0, [sp, #56]
    add sp, sp, #80
    b .Lpe_ret
.Lpe_op_time_days_from_civil:
    ldr x0, [x19, #0]
    ldr x1, [x19, #16]
    ldr x2, [x19, #32]
    bl pe_days_from_civil
    b .Lpe_ret

.Lpe_op_time_iso8601:
    sub sp, sp, #80
    ldr x0, [x19, #0]
    mov x1, sp
    bl pe_time_parts
    ldr x9, [sp, #0]
    cmp x9, #0
    b.lt .Lxiso_bad
    movz x11, #9999
    cmp x9, x11
    b.gt .Lxiso_bad
    mov x0, #21

    blr x20
    cbz x0, .Lxiso_fail
    mov x10, x0
    ldr x9, [sp, #0]
    mov x11, #1000

    udiv x12, x9, x11
    msub x9, x12, x11, x9
    add w12, w12, #'0'
    strb w12, [x10, #0]
    mov x11, #100

    udiv x12, x9, x11
    msub x9, x12, x11, x9
    add w12, w12, #'0'
    strb w12, [x10, #1]
    mov x11, #10

    udiv x12, x9, x11
    msub x9, x12, x11, x9
    add w12, w12, #'0'
    strb w12, [x10, #2]
    add w9, w9, #'0'
    strb w9, [x10, #3]
    mov w9, #'-'
    strb w9, [x10, #4]
    ldr x9, [sp, #8]
    mov x11, #10

    udiv x12, x9, x11
    msub x9, x12, x11, x9
    add w12, w12, #'0'
    strb w12, [x10, #5]
    add w9, w9, #'0'
    strb w9, [x10, #6]
    mov w9, #'-'
    strb w9, [x10, #7]
    ldr x9, [sp, #16]
    mov x11, #10

    udiv x12, x9, x11
    msub x9, x12, x11, x9
    add w12, w12, #'0'
    strb w12, [x10, #8]
    add w9, w9, #'0'
    strb w9, [x10, #9]
    mov w9, #'T'
    strb w9, [x10, #10]
    ldr x9, [sp, #24]
    mov x11, #10

    udiv x12, x9, x11
    msub x9, x12, x11, x9
    add w12, w12, #'0'
    strb w12, [x10, #11]
    add w9, w9, #'0'
    strb w9, [x10, #12]
    mov w9, #':'
    strb w9, [x10, #13]
    ldr x9, [sp, #32]
    mov x11, #10

    udiv x12, x9, x11
    msub x9, x12, x11, x9
    add w12, w12, #'0'
    strb w12, [x10, #14]
    add w9, w9, #'0'
    strb w9, [x10, #15]
    mov w9, #':'
    strb w9, [x10, #16]
    ldr x9, [sp, #40]
    mov x11, #10

    udiv x12, x9, x11
    msub x9, x12, x11, x9
    add w12, w12, #'0'
    strb w12, [x10, #17]
    add w9, w9, #'0'
    strb w9, [x10, #18]
    mov w9, #'Z'
    strb w9, [x10, #19]
    strb wzr, [x10, #20]
    mov x0, x10
    add sp, sp, #80
    b .Lpe_ret
.Lxiso_bad:
    bl pe_uuid_empty
    add sp, sp, #80
    b .Lpe_ret
.Lxiso_fail:
    mov x0, #-1
    add sp, sp, #80
    b .Lpe_ret

// ============================================================================
// Ops 93..95: encoding.base64UrlEncode / base32Encode / urlEncode
// ============================================================================
.Lpe_op_b64u_enc:
    sub sp, sp, #48
    ldr x19, [x19, #0]
    mov x0, x19
    bl pe_strlen
    mov x23, x0
    mov x10, #3
    udiv x11, x23, x10
    msub x12, x11, x10, x23
    lsl x25, x11, #2
    cbz x12, 1f
    add x25, x25, x12
    add x25, x25, #1
1:  add x0, x25, #1
    blr x20
    cbz x0, .Lb64ue_fail
    mov x26, x0
    adr x27, .Lb64u64_tbl
    mov x28, x23
    mov x2, #0
    mov w3, #0
    mov x4, #0
    mov x5, x19
.Lb64ue_in:
    cbz x28, .Lb64ue_flush
    lsl x2, x2, #8
    ldrb w6, [x5], #1
    orr x2, x2, x6
    add w3, w3, #8
    sub x28, x28, #1
.Lb64ue_emit:
    cmp w3, #6
    b.lt .Lb64ue_in
    sub w3, w3, #6
    lsr x6, x2, x3
    and x6, x6, #63
    ldrb w6, [x27, x6]
    strb w6, [x26, x4]
    add x4, x4, #1
    b .Lb64ue_emit
.Lb64ue_flush:
    cbz w3, .Lb64ue_done
    mov w7, #6
    sub w7, w7, w3
    lsl x6, x2, x7
    and x6, x6, #63
    ldrb w6, [x27, x6]
    strb w6, [x26, x4]
    add x4, x4, #1
.Lb64ue_done:
    strb wzr, [x26, x4]
    mov x0, x26
    add sp, sp, #48
    b .Lpe_ret
.Lb64ue_fail:
    mov x0, #-1
    add sp, sp, #48
    b .Lpe_ret
.Lb64u64_tbl: .ascii "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

.Lpe_op_base32_enc:
    sub sp, sp, #48
    ldr x19, [x19, #0]
    mov x0, x19
    bl pe_strlen
    mov x23, x0
    add x10, x23, #4
    mov x11, #5
    udiv x10, x10, x11
    lsl x25, x10, #3
    add x0, x25, #1
    blr x20
    cbz x0, .Lb32e_fail
    mov x26, x0
    adr x27, .Lb32e_tbl_a
    mov x28, x23
    mov x2, #0
    mov w3, #0
    mov x4, #0
    mov x5, x19
.Lb32e_in:
    cbz x28, .Lb32e_flush
    lsl x2, x2, #8
    ldrb w6, [x5], #1
    orr x2, x2, x6
    add w3, w3, #8
    sub x28, x28, #1
.Lb32e_emit:
    cmp w3, #5
    b.lt .Lb32e_in
    sub w3, w3, #5
    lsr x6, x2, x3
    and x6, x6, #31
    ldrb w6, [x27, x6]
    strb w6, [x26, x4]
    add x4, x4, #1
    b .Lb32e_emit
.Lb32e_flush:
    cbz w3, .Lb32e_pad
    mov w7, #5
    sub w7, w7, w3
    lsl x6, x2, x7
    and x6, x6, #31
    ldrb w6, [x27, x6]
    strb w6, [x26, x4]
    add x4, x4, #1
.Lb32e_pad:
    and x6, x4, #7
    cbz x6, .Lb32e_done
    mov w6, #'='
    strb w6, [x26, x4]
    add x4, x4, #1
    b .Lb32e_pad
.Lb32e_done:
    strb wzr, [x26, x4]
    mov x0, x26
    add sp, sp, #48
    b .Lpe_ret
.Lb32e_fail:
    mov x0, #-1
    add sp, sp, #48
    b .Lpe_ret
.Lb32e_tbl_a: .ascii "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
.Lurle_hex:   .ascii "0123456789ABCDEF"

.Lpe_op_url_enc:
    sub sp, sp, #48
    ldr x19, [x19, #0]
    mov x0, x19
    bl pe_strlen
    mov x23, x0
    mov x9, #0
    mov x11, #0
.Lurle_count:
    cmp x9, x23
    b.hs .Lurle_count_done
    ldrb w10, [x19, x9]
    sub w12, w10, #'A'
    cmp w12, #25
    b.ls .Lurle_plain
    sub w12, w10, #'a'
    cmp w12, #25
    b.ls .Lurle_plain
    sub w12, w10, #'0'
    cmp w12, #9
    b.ls .Lurle_plain
    cmp w10, #'-'
    b.eq .Lurle_plain
    cmp w10, #'_'
    b.eq .Lurle_plain
    cmp w10, #'.'
    b.eq .Lurle_plain
    cmp w10, #'~'
    b.eq .Lurle_plain
    add x11, x11, #3
    b .Lurle_count_next
.Lurle_plain:
    add x11, x11, #1
.Lurle_count_next:
    add x9, x9, #1
    b .Lurle_count
.Lurle_count_done:
    add x0, x11, #1
    mov x25, x11
    blr x20
    cbz x0, .Lurle_fail
    mov x26, x0
    adr x27, .Lurle_hex
    mov x9, #0
    mov x4, #0
.Lurle_fill:
    cmp x9, x23
    b.hs .Lurle_done
    ldrb w10, [x19, x9]
    sub w12, w10, #'A'
    cmp w12, #25
    b.ls .Lurle_out
    sub w12, w10, #'a'
    cmp w12, #25
    b.ls .Lurle_out
    sub w12, w10, #'0'
    cmp w12, #9
    b.ls .Lurle_out
    cmp w10, #'-'
    b.eq .Lurle_out
    cmp w10, #'_'
    b.eq .Lurle_out
    cmp w10, #'.'
    b.eq .Lurle_out
    cmp w10, #'~'
    b.eq .Lurle_out
    mov w12, #'%'
    strb w12, [x26, x4]
    lsr w12, w10, #4
    ldrb w12, [x27, x12]
    add x13, x4, #1
    strb w12, [x26, x13]
    and w12, w10, #15
    ldrb w12, [x27, x12]
    add x13, x4, #2
    strb w12, [x26, x13]
    add x4, x4, #3
    b .Lurle_fill_next
.Lurle_out:
    strb w10, [x26, x4]
    add x4, x4, #1
.Lurle_fill_next:
    add x9, x9, #1
    b .Lurle_fill
.Lurle_done:
    strb wzr, [x26, x4]
    mov x0, x26
    add sp, sp, #48
    b .Lpe_ret
.Lurle_fail:
    mov x0, #-1
    add sp, sp, #48
    b .Lpe_ret
