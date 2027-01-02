// compiler/backend/arm64/prod_ext/tls_kdf.s
// 100% Pure ARM64 Assembly: Connection Object Layout (.equ), MD5, Unified HMAC,
// RFC 8446 HKDF-Expand-Label (SHA-256 & SHA-384), RFC 5246 TLS 1.2 PRF (SHA-256 & SHA-384),
// RFC 2246 TLS 1.0/1.1 PRF, RFC 6101 SSL 3.0 PRF, Ed25519 / RSA (PSS & PKCS#1 v1.5) signing,
// PEM chain decoder, and RFC 5280 Ed25519 self-signed dev X.509 builder.

// ============================================================================
// 0. Connection / Listener Object Field Offsets (36864B allocation, #685)
//    Shared across tls_kdf.s, tls_record.s, and tls.s (included in that order).
// ============================================================================
.equ TLS_OBJ_SIZE,         36864
.equ TLS_MAGIC,            0       // 8B: 0x544C (conn) or 0x544D (listener)
.equ TLS_FD,               8       // 8B: socket fd
.equ TLS_IS_SERVER,        16      // 8B: 0=client, 1=server
.equ TLS_IS_DTLS,          24      // 8B: 0=TCP/TLS, 1=UDP/DTLS
.equ TLS_MIN_VER,          32      // 8B: min allowed protocol version
.equ TLS_MAX_VER,          40      // 8B: max allowed protocol version
.equ TLS_NEG_VER,          48      // 8B: negotiated protocol version
.equ TLS_CIPHER,           56      // 8B: negotiated cipher suite
.equ TLS_WRITE_SEQ,        64      // 8B: write record sequence number
.equ TLS_READ_SEQ,         72      // 8B: read record sequence number
.equ TLS_WRITE_EPOCH,      80      // 8B: DTLS write epoch
.equ TLS_READ_EPOCH,       88      // 8B: DTLS read epoch
.equ TLS_ENC_ACTIVE,       96      // 8B: bit0=write enc, bit1=read enc
.equ TLS_DTLS_MSG_SEQ,     104     // 8B: DTLS handshake message sequence
.equ TLS_PEER_SA,          112     // 32B: peer sockaddr
.equ TLS_PEER_SALEN,       144     // 8B: peer sockaddr length
.equ TLS_FLAGS,            152     // 8B: bit0=SHARED_FD(#539), bit1=EMS(#683), bit2=HAS_RI(#153)
.equ TLS_CLIENT_RANDOM,    160     // 32B: client_random
.equ TLS_SERVER_RANDOM,    192     // 32B: server_random
.equ TLS_WRITE_KEY,        224     // 32B: write symmetric key (16B or 32B)
.equ TLS_READ_KEY,         256     // 32B: read symmetric key (16B or 32B)
.equ TLS_WRITE_IV,         288     // 16B: write IV (4B/12B/16B)
.equ TLS_READ_IV,          304     // 16B: read IV (4B/12B/16B)
.equ TLS_WRITE_MAC,        320     // 32B: write MAC key (SSL3/CBC)
.equ TLS_READ_MAC,         352     // 32B: read MAC key (SSL3/CBC)
.equ TLS_RC4_W,            384     // 272B: RC4 write state
.equ TLS_RC4_R,            656     // 272B: RC4 read state
.equ TLS_MASTER_SECRET,    928     // 48B: master_secret (TLS<=1.2) / c_hs_secret (TLS 1.3, 32 or 48B)
.equ TLS_HS_SECRET,        976     // 48B: TLS 1.3 handshake_secret (32 or 48B)
.equ TLS_KEY_PRIV,         1040    // 32B: Ed25519 seed or ECDSA P-256 private scalar BE
.equ TLS_ED_PUB,           1072    // 32B: Ed25519 public key
.equ TLS_CERT_LEN,         1104    // 8B: inline leaf cert DER len (<=1024)
.equ TLS_CERT_DER,         1112    // 1024B: inline leaf cert DER (1112..2135)
.equ TLS_LAST_ERR,         2136    // 8B: last error / peer alert info
.equ TLS_TR_LEN,           2144    // 8B: transcript length
.equ TLS_TR_PTR,           2152    // 8B: transcript buffer ptr
.equ TLS_TR_CAP,           2160    // 8B: transcript buffer cap
.equ TLS_TR_INLINE,        2168    // 8176B: inline transcript buffer (2168..10343)
.equ TLS_RX_LEN,           10344   // 8B: decrypted/hs rx buffer len
.equ TLS_RX_POS,           10352   // 8B: decrypted/hs rx buffer pos
.equ TLS_RX_BUF,           10360   // 18432B: rx buffer (10360..28791)
.equ TLS_UDP_LEN,          28792   // 8B: DTLS datagram buffer len
.equ TLS_UDP_POS,          28800   // 8B: DTLS datagram buffer pos
.equ TLS_UDP_BUF,          28808   // 4080B: DTLS datagram buffer (28808..32887)
// High region (offset >= 32768; access via add x14, conn, #32768 + (FIELD - 32768))
.equ TLS_HI_BASE,          32768
.equ TLS_WRITE_AES_CTX,    33280   // 640B: cached write AES-GCM/CBC key schedule (#538)
.equ TLS_READ_AES_CTX,     33920   // 640B: cached read AES-GCM/CBC key schedule (#538)
.equ TLS_S_HS_SECRET,      34560   // 48B: TLS 1.3 s_hs_secret (32 or 48B)
.equ TLS_RSA_KEY_PTR,      34608   // 8B: parsed RSA private key struct (#89)
.equ TLS_KEY_TYPE,         34632   // 8B: 0=Ed25519, 1=ECDSA P-256, 2=RSA (#89)
.equ TLS_CHAIN_PTR,        34640   // 8B: multi-cert DER chain buffer (#89)
.equ TLS_CHAIN_CNT,        34648   // 8B: multi-cert DER chain count (#89)
.equ TLS_WRITE_AP_SEC,     34656   // 48B: TLS 1.3 current write traffic secret (#155, #683)
.equ TLS_READ_AP_SEC,      34704   // 48B: TLS 1.3 current read traffic secret (#155, #683)
.equ TLS_RAW_RX_PTR,       34752   // 8B: reusable 32KB raw TCP read buffer (#156, #687)
.equ TLS_RAW_RX_LEN,       34760   // 8B: valid bytes in raw_rx_buf
.equ TLS_RAW_RX_POS,       34768   // 8B: consume offset in raw_rx_buf
.equ TLS_TX_BUF_PTR,       34776   // 8B: reusable 20KB TX frame buffer (#156, #687)
.equ TLS_TX_PEND_POS,      34784   // 8B: partial non-blocking write offset (#156)
.equ TLS_TX_PEND_LEN,      34792   // 8B: partial non-blocking write total wire len (#156)
.equ TLS_TX_PEND_APP,      34800   // 8B: app payload bytes of pending frame (#156)
.equ TLS_ALPN_LEN,         34808   // 8B: negotiated ALPN protocol length (#683)
.equ TLS_ALPN_BUF,         34816   // 32B: negotiated ALPN protocol bytes (#683)
.equ TLS_DTLS_REPLAY_EPOCH, 34848  // 8B: DTLS anti-replay window epoch (H10)
.equ TLS_DTLS_REPLAY_MAX,   34856  // 8B: DTLS anti-replay max_seq + 1 (0=empty)
.equ TLS_DTLS_REPLAY_MASK,  34864  // 8B: DTLS 64-bit sliding anti-replay bitmap

// Connection flags (TLS_FLAGS)
.equ TLS_FLAG_SHARED_FD,   1       // bit 0: DTLS conn shares listener fd (#539)
.equ TLS_FLAG_EMS,         2       // bit 1: RFC 7627 Extended Master Secret (#683)
.equ TLS_FLAG_HAS_RI,      4       // bit 2: RFC 5746 renegotiation_info (#153)

// Documented negative error codes (#156, #557)
// Peer alerts return -(1000 + alert_desc), e.g., -1040 = handshake_failure, -1070 = protocol_version.
.equ TLS_ERR_IO,           -1      // generic / socket closed / I/O error
.equ TLS_ERR_PROTO_VER,    -2      // protocol_version mismatch (alert 70)
.equ TLS_ERR_HS_FAIL,      -3      // handshake_failure / no shared cipher or group (alert 40)
.equ TLS_ERR_BAD_MAC,      -4      // decrypt_error / bad_record_mac / bad Finished (alert 51)
.equ TLS_ERR_OVERFLOW,     -5      // record_overflow / message too large (alert 22)
.equ TLS_ERR_DECODE,       -6      // decode_error / malformed handshake (alert 50)
.equ TLS_ERR_UNEXPECTED,   -7      // unexpected_message (alert 10)
.equ TLS_ERR_ILLEGAL,      -8      // illegal_parameter (alert 47)
.equ TLS_ERR_INTERNAL,     -9      // internal_error / invalid config, key, or port (alert 80)
.equ TLS_ERR_AGAIN,        -11     // non-blocking EAGAIN / EWOULDBLOCK (#156)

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
// 2. Unified 64-byte-block HMAC (SHA-1 & MD5) (#836) + SHA-384 wrapper (#683)
// ============================================================================
// pe_hmac_sha1_raw(x0=key, x1=klen, x2=data, x3=dlen, x4=out20)
pe_hmac_sha1_raw:
    adr x5, pe_sha1_raw
    mov x6, #20
    b pe_hmac_64_raw

// pe_hmac_md5_raw(x0=key, x1=klen, x2=data, x3=dlen, x4=out16)
pe_hmac_md5_raw:
    adr x5, pe_md5_raw
    mov x6, #16

// pe_hmac_64_raw(x0=key, x1=klen, x2=data, x3=dlen, x4=out, x5=hash_fn, x6=dsize)
pe_hmac_64_raw:
    stp x29, x30, [sp, #-368]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..127]: kblk64, [sp+128..191]: ipad64, [sp+192..255]: opad64,
    // [sp+256..287]: inner_hash (contiguous right after opad64!), [sp+288]: hash_fn, [sp+296]: dsize
    mov x23, x0
    mov x24, x1
    mov x25, x2
    mov x26, x3
    mov x27, x4
    str x5, [sp, #288]
    str x6, [sp, #296]

    add x0, sp, #64
    mov w1, #0
    mov x2, #64
    bl pe_memset
    cmp x24, #64
    b.ls 1f
    mov x0, x23
    mov x1, x24
    add x2, sp, #64
    ldr x9, [sp, #288]
    blr x9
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
    add x2, sp, #256            // inner_hash right after opad64 at sp+192!
    ldr x9, [sp, #288]
    blr x9

    add x0, sp, #192            // opad64 || inner_hash (64 + dsize)
    ldr x1, [sp, #296]
    add x1, x1, #64
    mov x2, x27
    ldr x9, [sp, #288]
    blr x9

    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #368
    ret

// pe_hmac_sha384_tls(x0=key, x1=klen, x2=data, x3=dlen, x4=out48) (#683)
pe_hmac_sha384_tls:
    mov x5, #1
    b pe_hmac_sha512_raw

// ============================================================================
// 3. RFC 8446 HKDF-Expand-Label (SHA-256 & SHA-384, TLS 1.3 / DTLS 1.3, #683)
// ============================================================================
// pe_hkdf_expand_raw384(x0=prk48, x1=info, x2=ilen, x3=out, x4=olen)
pe_hkdf_expand_raw384:
    sub sp, sp, #656
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..111]: T(48B), [sp+112..623]: msg buf(512B), [sp+624]: olen, [sp+632]: pos
    mov x23, x0
    mov x24, x1
    mov x25, x2
    mov x26, x3
    str x4, [sp, #624]
    str xzr, [sp, #632]
    mov x27, #0                 // tlen
    mov x28, #1                 // ctr
1:  ldr x9, [sp, #632]
    ldr x10, [sp, #624]
    cmp x9, x10
    b.hs 9f
    add x0, sp, #112
    cbz x27, 2f
    add x1, sp, #64
    mov x2, #48
    bl pe_memcpy
2:  add x0, sp, #112
    add x0, x0, x27
    mov x1, x24
    mov x2, x25
    bl pe_memcpy
    add x11, sp, #112
    add x12, x27, x25
    strb w28, [x11, x12]
    add x3, x12, #1
    mov x0, x23
    mov x1, #48
    add x2, sp, #112
    add x4, sp, #64
    mov x5, #1
    bl pe_hmac_sha512_raw
    mov x27, #48
    add x28, x28, #1
    ldr x9, [sp, #632]
    ldr x10, [sp, #624]
    sub x11, x10, x9
    cmp x11, #48
    mov x12, #48
    csel x11, x12, x11, hi
    add x0, x26, x9
    add x1, sp, #64
    mov x2, x11
    str x11, [sp, #640]
    bl pe_memcpy
    ldr x11, [sp, #640]
    ldr x9, [sp, #632]
    add x9, x9, x11
    str x9, [sp, #632]
    b 1b
9:  ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #656
    ret

// pe_hkdf_expand_label_ex(x0=secret, x1=label_cstr, x2=ctx, x3=ctx_len, x4=out, x5=out_len, x6=is384)
pe_hkdf_expand_label_ex:
    stp x29, x30, [sp, #-240]!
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
    str x6, [sp, #224]      // is384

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
    ldr x9, [sp, #224]
    cbnz x9, 2f
    bl pe_hkdf_expand_raw
    b 3f
2:  bl pe_hkdf_expand_raw384
3:  ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #240
    ret

// ============================================================================
// 4 & 5. Unified P_hash + TLS 1.2 PRF (SHA-256 & SHA-384) + TLS 1.0/1.1 PRF (#836, #683)
// ============================================================================
// .Lpe_p_hash_xor(x0=secret, x1=slen, x2=full_seed, x3=fslen, x4=out, x5=out_len, x6=hmac_fn, x7=dsize<=48)
// XORs P_<hash>(secret, full_seed) into out[0..out_len-1].
.Lpe_p_hash_xor:
    sub sp, sp, #528
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..111]: tmpA(48B), [sp+112..159]: blk(48B),
    // [sp+160..207]: A(i) right before full_seed, [sp+208..463]: full_seed(256B)
    // [sp+464..527]: saved args
    str x0, [sp, #464]          // secret
    str x1, [sp, #472]          // slen
    str x4, [sp, #480]          // out
    str x5, [sp, #488]          // out_len
    str x3, [sp, #496]          // fslen
    str x6, [sp, #504]          // hmac_fn
    str x7, [sp, #512]          // dsize (16, 20, 32, or 48)
    add x9, sp, #208
    sub x9, x9, x7              // a_ptr = (sp+208) - dsize so A(i) is contiguous with full_seed!
    str x9, [sp, #520]

    add x0, sp, #208
    mov x1, x2
    mov x2, x3
    bl pe_memcpy

    // A(1) = HMAC(secret, full_seed) -> a_ptr
    ldr x0, [sp, #464]
    ldr x1, [sp, #472]
    add x2, sp, #208
    ldr x3, [sp, #496]
    ldr x4, [sp, #520]
    ldr x9, [sp, #504]
    blr x9

    mov x27, #0                 // pos = 0
.Lph_lp:
    ldr x28, [sp, #488]
    cmp x27, x28
    b.hs .Lph_done
    // blk = HMAC(secret, A(i) || full_seed)
    ldr x0, [sp, #464]
    ldr x1, [sp, #472]
    ldr x2, [sp, #520]
    ldr x3, [sp, #496]
    ldr x9, [sp, #512]
    add x3, x3, x9
    add x4, sp, #112
    ldr x9, [sp, #504]
    blr x9

    ldr x9, [sp, #488]
    sub x9, x9, x27
    ldr x10, [sp, #512]
    cmp x9, x10
    csel x9, x10, x9, hi
    ldr x11, [sp, #480]
    add x11, x11, x27
    add x12, sp, #112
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
    ldr x28, [sp, #488]
    cmp x27, x28
    b.hs .Lph_done
    // A(i+1) = HMAC(secret, A(i))
    add x0, sp, #64
    ldr x1, [sp, #520]
    ldr x2, [sp, #512]
    bl pe_memcpy
    ldr x0, [sp, #464]
    ldr x1, [sp, #472]
    add x2, sp, #64
    ldr x3, [sp, #512]
    ldr x4, [sp, #520]
    ldr x9, [sp, #504]
    blr x9
    b .Lph_lp

.Lph_done:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #528
    ret

// pe_tls12_prf_ex(x0=secret, x1=slen, x2=label_cstr, x3=seed, x4=seed_len, x5=out, x6=out_len, x7=is384)
pe_tls12_prf_ex:
    stp x29, x30, [sp, #-336]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..319]: full_seed (256B), [sp+320]: is384
    mov x23, x0
    mov x24, x1
    mov x25, x3
    mov x26, x4
    mov x27, x5
    mov x28, x6
    str x7, [sp, #320]
    str x2, [sp, #-16]!
    mov x0, x27
    mov w1, #0
    mov x2, x28
    bl pe_memset
    ldr x0, [sp]
    bl pe_strlen
    mov x9, x0
    ldr x1, [sp], #16
    str x9, [sp, #-16]!
    add x0, sp, #80             // sp_orig + 64
    mov x2, x9
    bl pe_memcpy
    ldr x9, [sp], #16
    add x0, sp, #64
    add x0, x0, x9
    mov x1, x25
    mov x2, x26
    str x9, [sp, #-16]!
    bl pe_memcpy
    ldr x9, [sp], #16
    add x3, x9, x26             // fslen
    mov x0, x23
    mov x1, x24
    add x2, sp, #64
    mov x4, x27
    mov x5, x28
    ldr x9, [sp, #320]
    adr x6, pe_hmac_sha256_raw
    mov x7, #32
    cbz x9, 1f
    adr x6, pe_hmac_sha384_tls
    mov x7, #48
1:  bl .Lpe_p_hash_xor
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #336
    ret

// pe_tls10_prf(x0=secret, x1=slen, x2=label_cstr, x3=seed, x4=seed_len, x5=out, x6=out_len)
pe_tls10_prf:
    stp x29, x30, [sp, #-352]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..319]: full_seed (256B), [sp+320]: fslen, [sp+328]: slen, [sp+336]: half
    mov x23, x0
    str x1, [sp, #328]
    mov x25, x3
    mov x26, x4
    mov x27, x5
    mov x28, x6
    str x2, [sp, #-16]!
    mov x0, x27
    mov w1, #0
    mov x2, x28
    bl pe_memset
    ldr x0, [sp]
    bl pe_strlen
    mov x24, x0
    ldr x1, [sp], #16
    add x0, sp, #64
    mov x2, x24
    bl pe_memcpy
    add x0, sp, #64
    add x0, x0, x24
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    add x24, x24, x26
    str x24, [sp, #320]         // fslen
    ldr x9, [sp, #328]
    add x10, x9, #1
    lsr x10, x10, #1
    str x10, [sp, #336]         // half
    // P_MD5(S1, full_seed) XORed into zeroed out
    mov x0, x23
    mov x1, x10
    add x2, sp, #64
    mov x3, x24
    mov x4, x27
    mov x5, x28
    adr x6, pe_hmac_md5_raw
    mov x7, #16
    bl .Lpe_p_hash_xor
    // P_SHA1(S2, full_seed) XORed into out
    ldr x9, [sp, #328]
    ldr x10, [sp, #336]
    sub x9, x9, x10
    add x0, x23, x9
    mov x1, x10
    add x2, sp, #64
    ldr x3, [sp, #320]
    mov x4, x27
    mov x5, x28
    adr x6, pe_hmac_sha1_raw
    mov x7, #20
    bl .Lpe_p_hash_xor
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #352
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
// 7. Pure-ARM64 RSA Signing (PKCS#1 & PKCS#8 parser, Montgomery ModExp,
//    RSASSA-PSS-SHA256 0x0804, RSASSA-PKCS1-SHA256 0x0401) (#89)
//    RSA key struct (2048B):
//      +0: n_bytes (64..512), +8: n_limbs (8..64), +16: n_bits, +24: n0_inv,
//      +32: n_le[512B], +544: d_le[512B], +1056: r2_le[512B]
// ============================================================================
// .Lder_tlv(x0=ptr, x1=end) -> x0=tag(-1 err), x1=val_ptr, x2=val_len, x3=next_ptr
.Lder_tlv:
    cmp x0, x1
    b.hs 9f
    ldrb w4, [x0], #1           // tag
    cmp x0, x1
    b.hs 9f
    ldrb w5, [x0], #1           // len byte
    tst w5, #0x80
    b.ne 1f
    mov x2, x5
    b 3f
1:  and w6, w5, #0x7F
    cbz w6, 9f
    cmp w6, #3
    b.hi 9f
    add x7, x0, x6
    cmp x7, x1
    b.hi 9f
    mov x2, #0
2:  ldrb w5, [x0], #1
    orr x2, x5, x2, lsl #8
    subs w6, w6, #1
    b.ne 2b
3:  add x3, x0, x2
    cmp x3, x1
    b.hi 9f
    mov x1, x0
    mov x0, x4
    ret
9:  mov x0, #-1
    ret

// .Lrsa_be_to_le(x0=dst_le, x1=src_be, x2=src_len, x3=k_limbs)
.Lrsa_be_to_le:
    mov x9, #0
1:  cmp x9, x3
    b.hs 2f
    str xzr, [x0, x9, lsl #3]
    add x9, x9, #1
    b 1b
2:  mov x9, #0                  // byte index in dst_le
    sub x10, x2, #1             // byte index in src_be (backwards)
3:  cmp x9, x2
    b.hs 4f
    ldrb w11, [x1, x10]
    strb w11, [x0, x9]
    add x9, x9, #1
    sub x10, x10, #1
    b 3b
4:  ret

// .Lrsa_le_to_be(x0=dst_be, x1=src_le, x2=n_bytes)
.Lrsa_le_to_be:
    mov x9, #0
    sub x10, x2, #1
1:  cmp x9, x2
    b.hs 2f
    ldrb w11, [x1, x10]
    strb w11, [x0, x9]
    add x9, x9, #1
    sub x10, x10, #1
    b 1b
2:  ret

// .Lrsa_mon_mul(x0=out, x1=a, x2=b, x3=rsa_key)
// CIOS Montgomery multiplication: out = a * b * R^{-1} mod n (k <= 64 limbs)
.Lrsa_mon_mul:
    sub sp, sp, #624
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..591]: T[66] (528B), [sp+592]: out, [sp+600]: n_ptr, [sp+608]: k, [sp+616]: n0_inv
    str x0, [sp, #592]
    mov x23, x1                 // a
    mov x24, x2                 // b
    add x25, x3, #32            // n_le
    ldr x26, [x3, #8]           // k = n_limbs
    ldr x27, [x3, #24]          // n0_inv
    str x25, [sp, #600]
    str x26, [sp, #608]
    str x27, [sp, #616]

    // Zero T[0..k+1]
    add x28, sp, #64            // T
    add x9, x26, #2
    mov x10, #0
0:  str xzr, [x28, x10, lsl #3]
    add x10, x10, #1
    cmp x10, x9
    b.lo 0b

    mov x0, #0                  // i = 0..k-1
.Lmm_outer:
    cmp x0, x26
    b.hs .Lmm_fin
    // Step 1: T += a[i] * b
    ldr x1, [x23, x0, lsl #3]   // ai
    mov x2, #0                  // carry
    mov x3, #0                  // j
1:  ldr x4, [x24, x3, lsl #3]   // b[j]
    mul x5, x1, x4              // lo
    umulh x6, x1, x4            // hi
    ldr x7, [x28, x3, lsl #3]   // T[j]
    adds x7, x7, x5
    adc x6, x6, xzr
    adds x7, x7, x2
    adc x2, x6, xzr
    str x7, [x28, x3, lsl #3]
    add x3, x3, #1
    cmp x3, x26
    b.lo 1b
    ldr x7, [x28, x26, lsl #3]  // T[k]
    adds x7, x7, x2
    str x7, [x28, x26, lsl #3]
    cset x8, hs                 // T[k+1] = carry
    add x9, x26, #1
    str x8, [x28, x9, lsl #3]

    // Step 2: m = T[0] * n0_inv; T = (T + m * n) >> 64
    ldr x7, [x28, #0]           // T[0]
    mul x1, x7, x27             // m
    ldr x4, [x25, #0]           // n[0]
    mul x5, x1, x4              // lo
    umulh x6, x1, x4            // hi
    adds xzr, x7, x5
    adc x2, x6, xzr             // carry
    mov x3, #1                  // j = 1..k-1
2:  cmp x3, x26
    b.hs 3f
    ldr x4, [x25, x3, lsl #3]   // n[j]
    mul x5, x1, x4
    umulh x6, x1, x4
    ldr x7, [x28, x3, lsl #3]   // T[j]
    adds x7, x7, x5
    adc x6, x6, xzr
    adds x7, x7, x2
    adc x2, x6, xzr
    sub x9, x3, #1
    str x7, [x28, x9, lsl #3]   // T[j-1]
    add x3, x3, #1
    b 2b
3:  ldr x7, [x28, x26, lsl #3]  // T[k]
    adds x7, x7, x2
    sub x9, x26, #1
    str x7, [x28, x9, lsl #3]   // T[k-1]
    add x9, x26, #1
    ldr x8, [x28, x9, lsl #3]   // T[k+1]
    adc x8, x8, xzr
    str x8, [x28, x26, lsl #3]  // T[k]
    str xzr, [x28, x9, lsl #3]  // T[k+1] = 0

    add x0, x0, #1
    b .Lmm_outer

.Lmm_fin:
    // Conditional subtract: if T[k] != 0 or T[0..k-1] >= n[0..k-1], out = T - n, else out = T
    ldr x0, [sp, #592]          // out
    ldr x7, [x28, x26, lsl #3]  // T[k]
    cbnz x7, .Lmm_sub
    sub x3, x26, #1
4:  ldr x4, [x28, x3, lsl #3]
    ldr x5, [x25, x3, lsl #3]
    cmp x4, x5
    b.hi .Lmm_sub
    b.lo .Lmm_copy
    cbz x3, .Lmm_sub            // equal -> subtract!
    sub x3, x3, #1
    b 4b
.Lmm_sub:
    mov x10, x28                // T_ptr
    mov x11, x25                // n_ptr
    mov x12, x0                 // out_ptr
    mov x3, x26                 // count = k
    subs xzr, xzr, xzr          // set C=1 (no borrow)
5:  ldr x4, [x10], #8
    ldr x5, [x11], #8
    sbcs x4, x4, x5
    str x4, [x12], #8
    sub x3, x3, #1              // sub (no 's') & cbnz preserve NZCV carry flag!
    cbnz x3, 5b
    b .Lmm_ret
.Lmm_copy:
    mov x3, #0
6:  ldr x4, [x28, x3, lsl #3]
    str x4, [x0, x3, lsl #3]
    add x3, x3, #1
    cmp x3, x26
    b.lo 6b
.Lmm_ret:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #624
    ret

// .Lrsa_mod_exp(x0=out_be, x1=in_be, x2=rsa_key)
// Computes out_be = in_be^d mod n (big-endian, length = rsa_key->n_bytes)
.Lrsa_mod_exp:
    sub sp, sp, #1600
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..575]: base_m(512B), [sp+576..1087]: acc_m(512B), [sp+1088..1599]: tmp(512B)
    mov x23, x0                 // out_be
    mov x24, x2                 // rsa_key
    ldr x25, [x24, #0]          // n_bytes
    ldr x26, [x24, #8]          // k = n_limbs
    // tmp = be_to_le(in_be)
    add x0, sp, #1088
    mov x2, x25
    mov x3, x26
    bl .Lrsa_be_to_le
    // base_m = mon_mul(tmp, r2_le)
    add x0, sp, #64
    add x1, sp, #1088
    add x2, x24, #1056          // r2_le
    mov x3, x24
    bl .Lrsa_mon_mul
    // tmp = 1 (in k limbs)
    add x0, sp, #1088
    mov w1, #0
    lsl x2, x26, #3
    bl pe_memset
    mov x9, #1
    str x9, [sp, #1088]
    // acc_m = mon_mul(1, r2_le) = R mod n
    add x0, sp, #576
    add x1, sp, #1088
    add x2, x24, #1056
    mov x3, x24
    bl .Lrsa_mon_mul

    // Find highest bit of d_le (up to 64*k - 1)
    lsl x27, x26, #6            // total bits = 64*k
    sub x27, x27, #1
    add x28, x24, #544          // d_le
1:  lsr x9, x27, #6
    ldr x10, [x28, x9, lsl #3]
    and x11, x27, #63
    lsr x10, x10, x11
    tst x10, #1
    b.ne 2f
    cbz x27, 4f
    sub x27, x27, #1
    b 1b
2:  // Binary square-and-multiply from highest set bit down to 0
    add x0, sp, #576
    add x1, sp, #576
    add x2, sp, #576
    mov x3, x24
    bl .Lrsa_mon_mul
    lsr x9, x27, #6
    ldr x10, [x28, x9, lsl #3]
    and x11, x27, #63
    lsr x10, x10, x11
    tbz x10, #0, 3f
    add x0, sp, #576
    add x1, sp, #576
    add x2, sp, #64
    mov x3, x24
    bl .Lrsa_mon_mul
3:  cbz x27, 4f
    sub x27, x27, #1
    b 2b
4:  // Convert out of Montgomery domain: acc_m = mon_mul(acc_m, 1)
    add x0, sp, #576
    add x1, sp, #576
    add x2, sp, #1088           // still holds 1!
    mov x3, x24
    bl .Lrsa_mon_mul
    // Store big-endian into out_be
    mov x0, x23
    add x1, sp, #576
    mov x2, x25
    bl .Lrsa_le_to_be

    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #1600
    ret

// pe_rsa_parse_der(x0=der, x1=dlen, x2=rsa_key2048) -> x0=0|-1
pe_rsa_parse_der:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x23, x2                 // rsa_key
    add x24, x0, x1             // end
    // 1. Outer SEQUENCE
    mov x1, x24
    bl .Lder_tlv
    cmp x0, #0x30
    b.ne .Lrpd_err
    mov x25, x1                 // p = seq body
    add x26, x1, x2             // seq_end
    // 2. Version INTEGER
    mov x0, x25
    mov x1, x26
    bl .Lder_tlv
    cmp x0, #0x02
    b.ne .Lrpd_err
    mov x25, x3
    // 3. Peek next TLV: 0x30 -> PKCS#8 wrapper, 0x02 -> PKCS#1 modulus n
    mov x0, x25
    mov x1, x26
    bl .Lder_tlv
    cmp x0, #0x02
    b.eq .Lrpd_got_n
    cmp x0, #0x30
    b.ne .Lrpd_err
    // PKCS#8 AlgorithmIdentifier: must contain RSA OID
    mov x27, x3                 // after alg_id
    mov x0, x1
    mov x1, x2
    adr x2, .Loid_rsa
    mov x3, #11
    bl .Lmemfind
    cmp x0, #0
    b.lt .Lrpd_err
    // Next TLV: OCTET STRING containing PKCS#1 RSAPrivateKey SEQUENCE
    mov x0, x27
    mov x1, x26
    bl .Lder_tlv
    cmp x0, #0x04
    b.ne .Lrpd_err
    add x26, x1, x2             // inner end
    mov x0, x1
    mov x1, x26
    bl .Lder_tlv
    cmp x0, #0x30
    b.ne .Lrpd_err
    add x26, x1, x2
    mov x0, x1
    mov x1, x26
    bl .Lder_tlv                // inner version INTEGER
    cmp x0, #0x02
    b.ne .Lrpd_err
    mov x0, x3
    mov x1, x26
    bl .Lder_tlv                // modulus n INTEGER
    cmp x0, #0x02
    b.ne .Lrpd_err

.Lrpd_got_n:
    // x1=n_ptr, x2=n_len, x3=after_n
    mov x25, x3
1:  cbz x2, .Lrpd_err
    ldrb w9, [x1]
    cbnz w9, 2f
    add x1, x1, #1
    sub x2, x2, #1
    b 1b
2:  cmp x2, #64
    b.lo .Lrpd_err
    cmp x2, #512
    b.hi .Lrpd_err
    // Must be odd modulus
    sub x9, x2, #1
    ldrb w10, [x1, x9]
    tbz w10, #0, .Lrpd_err
    str x2, [x23, #0]           // n_bytes
    add x27, x2, #7
    lsr x27, x27, #3            // k = n_limbs
    str x27, [x23, #8]
    // Compute exact n_bits = n_bytes*8 - leading_zeros_of_top_byte
    ldrb w9, [x1]
    clz w10, w9
    sub w10, w10, #24           // 0..7 leading zeros in top byte
    lsl x11, x2, #3
    sub x11, x11, x10
    str x11, [x23, #16]         // n_bits
    // Convert n to n_le at rsa_key+32
    add x0, x23, #32
    mov x3, x27
    bl .Lrsa_be_to_le
    // Skip publicExponent e (INTEGER)
    mov x0, x25
    mov x1, x26
    bl .Lder_tlv
    cmp x0, #0x02
    b.ne .Lrpd_err
    // Read privateExponent d (INTEGER)
    mov x0, x3
    mov x1, x26
    bl .Lder_tlv
    cmp x0, #0x02
    b.ne .Lrpd_err
3:  cbz x2, .Lrpd_err
    ldrb w9, [x1]
    cbnz w9, 4f
    add x1, x1, #1
    sub x2, x2, #1
    b 3b
4:  ldr x9, [x23, #0]           // n_bytes
    cmp x2, x9
    b.hi .Lrpd_err
    add x0, x23, #544           // d_le
    mov x3, x27
    bl .Lrsa_be_to_le

    // Compute n0_inv = -n[0]^{-1} mod 2^64 via 6 Newton iterations
    ldr x9, [x23, #32]          // n[0]
    mov x10, #1                 // inv
    mov x11, #6
5:  mul x12, x9, x10
    mov x13, #2
    sub x13, x13, x12
    mul x10, x10, x13
    subs x11, x11, #1
    b.ne 5b
    neg x10, x10
    str x10, [x23, #24]         // n0_inv

    // Compute r2_le = 2^(128*k) mod n at rsa_key+1056 by repeated doubling
    add x28, x23, #1056         // acc = r2_le
    mov x0, x28
    mov w1, #0
    mov x2, #512
    bl pe_memset
    mov x9, #1
    str x9, [x28, #0]           // acc = 1
    add x25, x23, #32           // n_le
    lsl x26, x27, #7            // 128 * k doublings!
6:  cbz x26, 8f
    // acc <<= 1 (with carry out in x11)
    mov x9, #0
    mov x11, #0
61: ldr x12, [x28, x9, lsl #3]
    lsr x13, x12, #63
    orr x12, x11, x12, lsl #1
    str x12, [x28, x9, lsl #3]
    mov x11, x13
    add x9, x9, #1
    cmp x9, x27
    b.lo 61b
    // If carry out != 0 or acc >= n, subtract n
    cbnz x11, 63f
    sub x9, x27, #1
62: ldr x12, [x28, x9, lsl #3]
    ldr x13, [x25, x9, lsl #3]
    cmp x12, x13
    b.hi 63f
    b.lo 65f
    cbz x9, 63f
    sub x9, x9, #1
    b 62b
63: mov x14, x28                // acc_ptr
    mov x15, x25                // n_ptr
    mov x9, x27                 // count = k
    subs xzr, xzr, xzr          // C=1 (no borrow)
64: ldr x12, [x14]
    ldr x13, [x15], #8
    sbcs x12, x12, x13
    str x12, [x14], #8
    sub x9, x9, #1              // preserves NZCV carry flag!
    cbnz x9, 64b
65: sub x26, x26, #1
    b 6b
8:  mov x0, #0
    b .Lrpd_ret
.Lrpd_err:
    mov x0, #-1
.Lrpd_ret:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// pe_rsa_pss_sha256_sign(x0=rsa_key, x1=msg, x2=mlen, x3=sig_out) -> x0=sig_len (or -1)
// RFC 8017 §8.1.1 / §9.1.1 RSASSA-PSS with SHA-256, MGF1-SHA256, sLen=32 (TLS scheme 0x0804)
pe_rsa_pss_sha256_sign:
    sub sp, sp, #736
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..575]: em_buf(512B), [sp+576..647]: M'(72B), [sp+648..683]: H(32B)||ctr(4B), [sp+688..719]: mask(32B)
    mov x23, x0                 // rsa_key
    mov x24, x3                 // sig_out
    ldr x25, [x23, #0]          // n_bytes
    ldr x26, [x23, #16]         // n_bits
    sub x26, x26, #1            // emBits = n_bits - 1
    add x27, x26, #7
    lsr x27, x27, #3            // emLen
    cmp x27, #66
    b.lo .Lpss_err
    // Build M' = 8x0x00 || SHA256(msg) || salt(32B) at [sp+576..647]
    str xzr, [sp, #576]
    mov x0, x1
    mov x1, x2
    add x2, sp, #584            // mHash(32B)
    bl pe_sha256_raw
    add x0, sp, #616            // salt(32B)
    mov x1, #32
    bl pe_getrandom
    cbnz x0, .Lpss_err
    // H = SHA256(M', 72) -> [sp+648..679]
    add x0, sp, #576
    mov x1, #72
    add x2, sp, #648
    bl pe_sha256_raw
    // Zero full n_bytes em_buf at [sp+64]
    add x0, sp, #64
    mov w1, #0
    mov x2, x25
    bl pe_memset
    // Right-align emLen inside n_bytes: em_ptr = (sp+64) + (n_bytes - emLen)
    sub x9, x25, x27
    add x28, sp, #64
    add x28, x28, x9            // em_ptr
    sub x9, x27, #33            // dbLen = emLen - 33
    // DB = 00..00 || 0x01 || salt(32B)
    sub x10, x9, #33
    mov w11, #0x01
    strb w11, [x28, x10]
    add x0, x28, x10
    add x0, x0, #1
    add x1, sp, #616            // salt
    mov x2, #32
    str x9, [sp, #720]          // save dbLen
    bl pe_memcpy
    // MGF1-SHA256(H, dbLen) XORed into em_ptr[0..dbLen-1]
    ldr x9, [sp, #720]          // dbLen
    mov x10, #0                 // pos
    mov w11, #0                 // ctr
1:  cmp x10, x9
    b.hs 3f
    rev w12, w11
    str w12, [sp, #680]         // be32(ctr) right after H[32] at sp+648
    stp x9, x10, [sp, #-16]!
    str x11, [sp, #-16]!
    add x0, sp, #648 + 32
    mov x1, #36
    add x2, sp, #688 + 32
    bl pe_sha256_raw
    ldr x11, [sp], #16
    ldp x9, x10, [sp], #16
    sub x12, x9, x10
    cmp x12, #32
    mov x13, #32
    csel x12, x13, x12, hi
    add x14, sp, #688
    mov x15, #0
2:  cmp x15, x12
    b.hs 25f
    add x0, x10, x15
    ldrb w1, [x28, x0]
    ldrb w2, [x14, x15]
    eor w1, w1, w2
    strb w1, [x28, x0]
    add x15, x15, #1
    b 2b
25: add x10, x10, x12
    add w11, w11, #1
    b 1b
3:  // Clear top (8*emLen - emBits) bits of em_ptr[0]
    lsl x10, x27, #3
    sub x10, x10, x26           // shift in 0..7
    mov w11, #0xFF
    lsr w11, w11, w10
    ldrb w12, [x28, #0]
    and w12, w12, w11
    strb w12, [x28, #0]
    // Append H[32] at em_ptr + dbLen and 0xBC at em_ptr + emLen - 1
    ldr x9, [sp, #720]
    add x0, x28, x9
    add x1, sp, #648
    mov x2, #32
    bl pe_memcpy
    sub x10, x27, #1
    mov w11, #0xBC
    strb w11, [x28, x10]
    // sig = EM^d mod n
    mov x0, x24
    add x1, sp, #64
    mov x2, x23
    bl .Lrsa_mod_exp
    mov x0, x25
    b 9f
.Lpss_err:
    mov x0, #-1
9:  ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #736
    ret

// pe_rsa_pkcs1_sha256_sign(x0=rsa_key, x1=msg, x2=mlen, x3=sig_out) -> x0=sig_len (or -1)
// RFC 8017 §8.2.1 RSASSA-PKCS1-v1_5 with SHA-256 (TLS 1.2 scheme 0x0401)
pe_rsa_pkcs1_sha256_sign:
    sub sp, sp, #608
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    // [sp+48..559]: em_buf(512B), [sp+560..591]: digest(32B)
    mov x23, x0
    mov x24, x3
    ldr x25, [x23, #0]          // n_bytes
    cmp x25, #62
    b.lo 8f
    mov x0, x1
    mov x1, x2
    add x2, sp, #560
    bl pe_sha256_raw
    // EM = 00 01 || FF...(n_bytes - 54) || 00 || DigestInfo(19B) || SHA256(32B)
    add x26, sp, #48
    strb wzr, [x26, #0]
    mov w9, #1
    strb w9, [x26, #1]
    sub x9, x25, #54            // ps_len
    add x0, x26, #2
    mov w1, #0xFF
    mov x2, x9
    str x9, [sp, #592]
    bl pe_memset
    ldr x9, [sp, #592]
    add x10, x9, #2
    strb wzr, [x26, x10]
    add x10, x10, #1
    str x10, [sp, #592]
    add x0, x26, x10
    adr x1, .Lrsa_sha256_di
    mov x2, #19
    bl pe_memcpy
    ldr x10, [sp, #592]
    add x0, x26, x10
    add x0, x0, #19
    add x1, sp, #560
    mov x2, #32
    bl pe_memcpy
    mov x0, x24
    mov x1, x26
    mov x2, x23
    bl .Lrsa_mod_exp
    mov x0, x25
    b 9f
8:  mov x0, #-1
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #608
    ret

.Lrsa_sha256_di:
    .byte 0x30,0x31,0x30,0x0d,0x06,0x09,0x60,0x86,0x48,0x01,0x65,0x03,0x04,0x02,0x01,0x05,0x00,0x04,0x20
.p2align 2

// ============================================================================
// 8. Callable Ed25519 pub & sign wrappers + PEM Base64 Decoder + X.509 Cert Builder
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

// pe_pem_decode_next(x0=pem_cstr, x1=out, x2=max_len) -> x0=decoded_len, x1=next_pem_ptr (#89)
// pe_pem_decode(x0=pem_cstr, x1=out, x2=max_len) -> x0=decoded_len
pe_pem_decode:
pe_pem_decode_next:
    cbz x0, .Lpem_zero
    mov x3, x0
    // Skip leading whitespace / text until "-----" or base64 char
0:  ldrb w9, [x3]
    cbz w9, .Lpem_zero
    cmp w9, #' '
    b.eq 01f
    cmp w9, #10
    b.eq 01f
    cmp w9, #13
    b.eq 01f
    cmp w9, #9
    b.ne 02f
01: add x3, x3, #1
    b 0b
02: cmp w9, #'-'
    b.ne .Lpem_b64
1:  ldrb w9, [x3], #1
    cbz w9, .Lpem_zero
    cmp w9, #10
    b.ne 1b
.Lpem_b64:
    mov x4, #0              // out_len
    mov w5, #0              // bitbuf
    mov w6, #0              // nbits
2:  ldrb w9, [x3], #1
    cbz w9, .Lpem_eof
    cmp w9, #'-'
    b.eq .Lpem_endline
    cmp w9, #'='
    b.eq .Lpem_skip_end
    // Map base64 char
    cmp w9, #'A'
    b.lo 3f
    cmp w9, #'Z'
    b.hi 3f
    sub w10, w9, #'A'
    b 7f
3:  cmp w9, #'a'
    b.lo 4f
    cmp w9, #'z'
    b.hi 4f
    sub w10, w9, #71
    b 7f
4:  cmp w9, #'0'
    b.lo 5f
    cmp w9, #'9'
    b.hi 5f
    add w10, w9, #4
    b 7f
5:  cmp w9, #'+'
    b.ne 6f
    mov w10, #62
    b 7f
6:  cmp w9, #'/'
    b.ne 2b                 // skip whitespace/CR/LF
    mov w10, #63
7:  lsl w5, w5, #6
    orr w5, w5, w10
    add w6, w6, #6
    cmp w6, #8
    b.lo 2b
    sub w6, w6, #8
    lsr w11, w5, w6
    cmp x4, x2
    b.hs .Lpem_skip_end
    strb w11, [x1, x4]
    add x4, x4, #1
    b 2b
.Lpem_skip_end:
    // Advance past any remaining padding and "-----END ...-----\n"
8:  ldrb w9, [x3]
    cbz w9, .Lpem_done
    add x3, x3, #1
    cmp w9, #'-'
    b.ne 8b
.Lpem_endline:
81: ldrb w9, [x3]
    cbz w9, .Lpem_done
    add x3, x3, #1
    cmp w9, #10
    b.ne 81b
    b .Lpem_done
.Lpem_eof:
    sub x3, x3, #1
.Lpem_done:
    mov x0, x4
    mov x1, x3
    ret
.Lpem_zero:
    mov x0, #0
    mov x1, x0
    ret

// .Lmemfind(x0=hay, x1=hlen, x2=ndl, x3=nlen) -> x0=offset or -1
.Lmemfind:
    cmp x1, x3
    b.lo 8f
    sub x4, x1, x3
    mov x5, #0
1:  cmp x5, x4
    b.hi 8f
    mov x6, #0
2:  cmp x6, x3
    b.hs 7f
    add x7, x5, x6
    ldrb w8, [x0, x7]
    ldrb w9, [x2, x6]
    cmp w8, w9
    b.ne 3f
    add x6, x6, #1
    b 2b
3:  add x5, x5, #1
    b 1b
7:  mov x0, x5
    ret
8:  mov x0, #-1
    ret

// pe_tls_setup_cert(x0=conn, x1=certPem, x2=keyPem) -> x0=0 ok, -1 unsupported key
// Supports Ed25519 (key_type=0), ECDSA P-256 (key_type=1), RSA (key_type=2) + multi-cert PEM chains (#89)
// Auto-generates unique RFC 5280 Ed25519 self-signed dev cert with random serial, SHA-1 SKI, CA=FALSE, SAN (#686)
pe_tls_setup_cert:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x23, x0             // conn
    mov x24, x1             // certPem
    mov x25, x2             // keyPem

    // Clear key_type, chain_ptr, chain_cnt, rsa_key_ptr
    add x14, x23, #TLS_HI_BASE
    str xzr, [x14, #(TLS_RSA_KEY_PTR - TLS_HI_BASE)]
    str xzr, [x14, #(TLS_KEY_TYPE - TLS_HI_BASE)]
    str xzr, [x14, #(TLS_CHAIN_PTR - TLS_HI_BASE)]
    str xzr, [x14, #(TLS_CHAIN_CNT - TLS_HI_BASE)]

    // 1. Setup private key (Ed25519, ECDSA P-256, or RSA from PEM; else random Ed25519 seed)
    cbz x25, .Lsc_rand_ed
    ldrb w9, [x25]
    cbz w9, .Lsc_rand_ed
    mov x0, #4096
    blr x20
    cbz x0, .Lsc_key_err
    mov x27, x0             // key_der buf (4096B — handles up to RSA-4096!)
    mov x0, x25
    mov x1, x27
    mov x2, #4096
    bl pe_pem_decode
    mov x26, x0             // kder_len
    cmp x26, #32
    b.lo .Lsc_key_err

    // Check for Ed25519 OID: 06 03 2b 65 70
    mov x0, x27
    mov x1, x26
    adr x2, .Loid_ed25519
    mov x3, #5
    bl .Lmemfind
    cmp x0, #0
    b.lt .Lsc_chk_p256
    // Ed25519 PKCS#8: last 32 bytes are the seed
    sub x9, x26, #32
    add x0, x23, #TLS_KEY_PRIV
    add x1, x27, x9
    mov x2, #32
    bl pe_memcpy
    add x0, x23, #TLS_KEY_PRIV
    add x1, x23, #TLS_ED_PUB
    bl pe_ed25519_pub_raw
    b .Lsc_certs

.Lsc_chk_p256:
    // Check for P-256 OID (06 08 2a 86 48 ce 3d 03 01 07) + SEC1 prefix (02 01 01 04 20)
    mov x0, x27
    mov x1, x26
    adr x2, .Loid_p256
    mov x3, #10
    bl .Lmemfind
    cmp x0, #0
    b.lt .Lsc_chk_rsa
    mov x0, x27
    mov x1, x26
    adr x2, .Lsec1_ec_hdr
    mov x3, #5
    bl .Lmemfind
    cmp x0, #0
    b.lt .Lsc_key_err
    add x9, x0, #5
    add x10, x9, #32
    cmp x10, x26
    b.hi .Lsc_key_err
    add x0, x23, #TLS_KEY_PRIV  // store 32B P-256 private scalar BE
    add x1, x27, x9
    mov x2, #32
    bl pe_memcpy
    add x14, x23, #TLS_HI_BASE
    mov x10, #1                 // key_type = 1 (ECDSA P-256)
    str x10, [x14, #(TLS_KEY_TYPE - TLS_HI_BASE)]
    b .Lsc_certs

.Lsc_chk_rsa:
    // Try RSA PKCS#1 or PKCS#8 private key (#89)
    mov x0, #2048
    blr x20
    cbz x0, .Lsc_key_err
    mov x28, x0                 // rsa_key struct (2048B)
    mov x0, x27
    mov x1, x26
    mov x2, x28
    bl pe_rsa_parse_der
    cmp x0, #0
    b.lt .Lsc_key_err
    add x14, x23, #TLS_HI_BASE
    str x28, [x14, #(TLS_RSA_KEY_PTR - TLS_HI_BASE)]
    mov x10, #2                 // key_type = 2 (RSA)
    str x10, [x14, #(TLS_KEY_TYPE - TLS_HI_BASE)]
    b .Lsc_certs

.Lsc_rand_ed:
    add x0, x23, #TLS_KEY_PRIV
    mov x1, #32
    bl pe_getrandom
    cbnz x0, .Lsc_key_err
    add x0, x23, #TLS_KEY_PRIV
    add x1, x23, #TLS_ED_PUB
    bl pe_ed25519_pub_raw

.Lsc_certs:
    // 2. Decode certificate chain (1 or more PEM certificates, #89)
    cbz x24, .Lsc_autogen
    ldrb w9, [x24]
    cbz w9, .Lsc_autogen
    mov x0, #32768
    blr x20
    cbz x0, .Lsc_key_err
    mov x26, x0             // chain_buf
    mov x27, #0             // chain_off
    mov x28, #0             // chain_cnt
.Lsc_cert_lp:
    mov x9, #32764
    cmp x27, x9
    b.hs .Lsc_cert_done
    mov x0, x24
    add x1, x26, x27
    add x1, x1, #4          // DER bytes right after u32 len
    sub x2, x9, x27
    bl pe_pem_decode_next
    cbz x0, .Lsc_cert_done
    mov x24, x1             // advance pem_ptr
    str w0, [x26, x27]      // store u32 cert_len
    // Also copy first cert into inline TLS_CERT_DER if <= 1024B for SSL2/backwards compat
    cbnz x28, 25f
    cmp x0, #1024
    b.hi 25f
    str x0, [x23, #TLS_CERT_LEN]
    stp x0, xzr, [sp, #-16]!
    add x0, x23, #TLS_CERT_DER
    add x1, x26, x27
    add x1, x1, #4
    ldr x2, [sp]
    bl pe_memcpy
    ldp x0, xzr, [sp], #16
25: add x27, x27, #4
    add x27, x27, x0
    add x28, x28, #1
    cmp x28, #16
    b.lo .Lsc_cert_lp
.Lsc_cert_done:
    cbz x28, .Lsc_autogen
    add x14, x23, #TLS_HI_BASE
    str x26, [x14, #(TLS_CHAIN_PTR - TLS_HI_BASE)]
    str x28, [x14, #(TLS_CHAIN_CNT - TLS_HI_BASE)]
    mov x0, #0
    b .Lsc_ret

.Lsc_autogen:
    // Only auto-generate an Ed25519 dev cert when using an Ed25519 key (key_type == 0, #89)
    add x14, x23, #TLS_HI_BASE
    ldr x9, [x14, #(TLS_KEY_TYPE - TLS_HI_BASE)]
    cbnz x9, .Lsc_key_err
    // Auto-build 320-byte RFC 5280 Ed25519 self-signed dev cert (#686):
    //   unique 20B random serial, SHA-1(ed_pub) SKI, CA=FALSE, SAN(localhost, 127.0.0.1, ::1)
    add x26, x23, #TLS_CERT_DER
    mov w9, #0x30
    strb w9, [x26, #0]
    mov w9, #0x82
    strb w9, [x26, #1]
    mov w9, #0x01
    strb w9, [x26, #2]
    mov w9, #0x3c
    strb w9, [x26, #3]
    add x0, x26, #4
    adr x1, .Lx509_tbs_tmpl
    mov x2, #242
    bl pe_memcpy
    // Unique positive 20B random serial at cert + 14 (4 + 10)
    add x0, x26, #14
    mov x1, #20
    bl pe_getrandom
    cbnz x0, .Lsc_key_err
    ldrb w9, [x26, #14]
    and w9, w9, #0x3f
    orr w9, w9, #0x40
    strb w9, [x26, #14]
    // Plug ed_pub[32] at cert + 119 (4 + 115)
    add x0, x26, #119
    add x1, x23, #TLS_ED_PUB
    mov x2, #32
    bl pe_memcpy
    // Plug SHA-1(ed_pub)[20] as SubjectKeyIdentifier at cert + 166 (4 + 162)
    add x0, x23, #TLS_ED_PUB
    mov x1, #32
    add x2, x26, #166
    bl pe_sha1_raw
    // Append signatureAlgorithm + BIT STRING header (10B) at cert + 246
    add x0, x26, #246
    adr x1, .Lx509_sig_hdr
    mov x2, #10
    bl pe_memcpy
    // Sign TBS (242B at cert + 4) with Ed25519 -> sig64 at cert + 256
    add x0, x23, #TLS_KEY_PRIV
    add x1, x26, #4
    mov x2, #242
    add x3, x26, #256
    bl pe_ed25519_sign_raw
    mov x9, #320
    str x9, [x23, #TLS_CERT_LEN]
    mov x0, #0
    b .Lsc_ret

.Lsc_key_err:
    mov x0, #-1
.Lsc_ret:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

.Loid_ed25519:
    .byte 0x06,0x03,0x2b,0x65,0x70
.Loid_p256:
    .byte 0x06,0x08,0x2a,0x86,0x48,0xce,0x3d,0x03,0x01,0x07
.Loid_rsa:
    .byte 0x06,0x09,0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x01
.Lsec1_ec_hdr:
    .byte 0x02,0x01,0x01,0x04,0x20
// RFC 5280 Ed25519 self-signed X.509 v3 dev TBS template (242B, CA=FALSE, SAN=localhost/127.0.0.1/::1, #686)
.Lx509_tbs_tmpl:
    .byte 0x30,0x81,0xef,0xa0,0x03,0x02,0x01,0x02,0x02,0x14,0x41,0x00,0x00,0x00,0x00,0x00
    .byte 0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x30,0x05
    .byte 0x06,0x03,0x2b,0x65,0x70,0x30,0x0f,0x31,0x0d,0x30,0x0b,0x06,0x03,0x55,0x04,0x03
    .byte 0x0c,0x04,0x6c,0x75,0x6d,0x61,0x30,0x1e,0x17,0x0d,0x32,0x30,0x30,0x31,0x30,0x31
    .byte 0x30,0x30,0x30,0x30,0x30,0x30,0x5a,0x17,0x0d,0x34,0x39,0x31,0x32,0x33,0x31,0x32
    .byte 0x33,0x35,0x39,0x35,0x39,0x5a,0x30,0x0f,0x31,0x0d,0x30,0x0b,0x06,0x03,0x55,0x04
    .byte 0x03,0x0c,0x04,0x6c,0x75,0x6d,0x61,0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70
    .byte 0x03,0x21,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00
    .byte 0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00
    .byte 0x00,0x00,0x00,0xa3,0x5d,0x30,0x5b,0x30,0x1d,0x06,0x03,0x55,0x1d,0x0e,0x04,0x16
    .byte 0x04,0x14,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00
    .byte 0x00,0x00,0x00,0x00,0x00,0x00,0x30,0x0c,0x06,0x03,0x55,0x1d,0x13,0x01,0x01,0xff
    .byte 0x04,0x02,0x30,0x00,0x30,0x2c,0x06,0x03,0x55,0x1d,0x11,0x04,0x25,0x30,0x23,0x82
    .byte 0x09,0x6c,0x6f,0x63,0x61,0x6c,0x68,0x6f,0x73,0x74,0x87,0x04,0x7f,0x00,0x00,0x01
    .byte 0x87,0x10,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00
    .byte 0x00,0x01
.Lx509_sig_hdr:
    .byte 0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x41,0x00
.p2align 2
