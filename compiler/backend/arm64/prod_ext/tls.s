// compiler/backend/arm64/prod_ext/tls.s
// 100% Pure ARM64 Assembly: 9-Version SSL/TLS/DTLS Handshake Engine & Ops 32..46
// Versions supported (Client + Server):
//   0x0002 = SSL 2.0   (opt-in only)
//   0x0300 = SSL 3.0   (opt-in only)
//   0x0301 = TLS 1.0   (opt-in only)
//   0x0302 = TLS 1.1   (opt-in only)
//   0x0303 = TLS 1.2   (default enabled, OpenSSL interop)
//   0x0304 = TLS 1.3   (default enabled, OpenSSL interop)
//   0xFEFF = DTLS 1.0  (opt-in only)
//   0xFEFD = DTLS 1.2  (default DTLS enabled, OpenSSL interop)
//   0xFEFC = DTLS 1.3  (default DTLS enabled)
//
// Features:
//   - Named .equ connection offsets & deduplicated key setup (#685)
//   - Strict version range & port validation (#684)
//   - Multi-cert PEM chains + Ed25519 / ECDSA P-256 / RSA server certs (#89)
//   - Full client supported_versions list (#152) & partial-overlap server negotiation (#556)
//   - Server cipher suite matching & conditional renegotiation_info (#153)
//   - TLS 1.3 HelloRetryRequest (#154) & KeyUpdate (#155)
//   - AES-256-GCM-SHA384 & RFC 7627 Extended Master Secret (#683)
//   - Fast fixed-base X25519 keygen (#682)
//   - DTLS wrapFd defaults & shared-fd close semantics (#539)
//   - Distinct negative error codes + fatal peer alerts (#557)
//   - Non-blocking EAGAIN preservation & buffered single-read framing (#156, #687)

// ============================================================================
// 1. Version Ranking, Range Validation (#684), Alerts (#557) & HS Framing
// ============================================================================
// tls_ver_rank(x0=ver) -> x0=1..9 (0=invalid; 1..6=SSL/TLS, 7..9=DTLS)
tls_ver_rank:
    cmp x0, #0x0002
    b.eq 1f
    cmp x0, #0x0300
    b.eq 2f
    cmp x0, #0x0301
    b.eq 3f
    cmp x0, #0x0302
    b.eq 4f
    cmp x0, #0x0303
    b.eq 5f
    cmp x0, #0x0304
    b.eq 6f
    mov x9, #0xFEFF
    cmp x0, x9
    b.eq 7f
    mov x9, #0xFEFD
    cmp x0, x9
    b.eq 8f
    mov x9, #0xFEFC
    cmp x0, x9
    b.eq 9f
    mov x0, #0
    ret
1:  mov x0, #1
    ret
2:  mov x0, #2
    ret
3:  mov x0, #3
    ret
4:  mov x0, #4
    ret
5:  mov x0, #5
    ret
6:  mov x0, #6
    ret
7:  mov x0, #7
    ret
8:  mov x0, #8
    ret
9:  mov x0, #9
    ret

// tls_ver_allowed(x0=min_ver, x1=max_ver, x2=ver) -> x0=1|0
tls_ver_allowed:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    mov x23, x1
    mov x24, x2
    bl tls_ver_rank
    mov x11, x0             // rmin
    mov x0, x23
    bl tls_ver_rank
    mov x12, x0             // rmax
    mov x0, x24
    bl tls_ver_rank         // rv
    cbz x11, 8f
    cbz x12, 8f
    cbz x0, 8f
    cmp x0, x11
    b.lo 8f
    cmp x0, x12
    b.hi 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// tls_validate_ver_range(x0=min_ver, x1=max_ver, x2=is_dtls)
//   -> x0=0 (ok) | TLS_ERR_INTERNAL(-9), x1=resolved_min, x2=resolved_max (#684, #539)
tls_validate_ver_range:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    str x25, [sp, #32]
    mov x23, x0             // min
    mov x24, x1             // max
    mov x25, x2             // is_dtls
    cbnz x25, 1f
    // TLS defaults when 0
    cbnz x23, 21f
    mov x23, #0x0303
21: cbnz x24, 22f
    mov x24, #0x0304
22: mov x0, x23
    bl tls_ver_rank
    mov x11, x0
    mov x0, x24
    bl tls_ver_rank
    mov x12, x0
    // Require 1 <= rmin <= rmax <= 6
    cbz x11, 8f
    cmp x11, #6
    b.hi 8f
    cbz x12, 8f
    cmp x12, #6
    b.hi 8f
    cmp x11, x12
    b.hi 8f
    b 7f
1:  // DTLS defaults when 0
    cbnz x23, 11f
    mov x23, #0xFEFD
11: cbnz x24, 12f
    mov x24, #0xFEFC
12: mov x0, x23
    bl tls_ver_rank
    mov x11, x0
    mov x0, x24
    bl tls_ver_rank
    mov x12, x0
    // Require 7 <= rmin <= rmax <= 9
    cmp x11, #7
    b.lo 8f
    cmp x11, #9
    b.hi 8f
    cmp x12, #7
    b.lo 8f
    cmp x12, #9
    b.hi 8f
    cmp x11, x12
    b.hi 8f
7:  mov x0, #0
    mov x1, x23
    mov x2, x24
    b 9f
8:  mov x0, #TLS_ERR_INTERNAL
    mov x1, #0
    mov x2, #0
9:  ldr x25, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tls_send_hs(x0=conn, x1=hs_type, x2=body, x3=blen, x4=add_tr) -> x0=0|<0
tls_send_hs:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x23, x0             // conn
    mov x24, x1             // hs_type
    mov x25, x2             // body
    mov x26, x3             // blen
    mov x27, x4             // add_tr

    add x0, x26, #32
    blr x20
    cbz x0, 8f
    mov x28, x0             // msg buf
    ldr x9, [x23, #TLS_IS_DTLS]
    cbnz x9, 1f
    // 4-byte TLS handshake header
    strb w24, [x28, #0]
    lsr w10, w26, #16
    strb w10, [x28, #1]
    lsr w10, w26, #8
    strb w10, [x28, #2]
    strb w26, [x28, #3]
    add x0, x28, #4
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    add x26, x26, #4
    b 2f
1:  // 12-byte DTLS handshake header
    strb w24, [x28, #0]
    lsr w10, w26, #16
    strb w10, [x28, #1]
    lsr w10, w26, #8
    strb w10, [x28, #2]
    strb w26, [x28, #3]
    ldr x10, [x23, #TLS_DTLS_MSG_SEQ]
    add x11, x10, #1
    str x11, [x23, #TLS_DTLS_MSG_SEQ]
    lsr w11, w10, #8
    strb w11, [x28, #4]
    strb w10, [x28, #5]
    strb wzr, [x28, #6]     // frag_off = 0
    strb wzr, [x28, #7]
    strb wzr, [x28, #8]
    lsr w10, w26, #16       // frag_len = blen
    strb w10, [x28, #9]
    lsr w10, w26, #8
    strb w10, [x28, #10]
    strb w26, [x28, #11]
    add x0, x28, #12
    mov x1, x25
    mov x2, x26
    bl pe_memcpy
    add x26, x26, #12
2:  cbz x27, 3f
    mov x0, x23
    mov x1, x28
    mov x2, x26
    bl tls_tr_append
    cmp x0, #0
    b.lt 9f
3:  mov x0, x23
    mov x1, #0x16
    mov x2, x28
    mov x3, x26
    bl tls_send_record
    b 9f
8:  mov x0, #TLS_ERR_INTERNAL
9:  ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tls_recv_hs(x0=conn, x1=body_out, x2=max_len, x3=add_tr) -> x0=blen|<0, x1=hs_type
// Handles coalesced handshake messages, large multi-record messages up to 64 KiB (#281),
// and maps peer alerts to -(1000 + desc) (#557).
tls_recv_hs:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64]: hdr_sz (4 or 12), [sp+72]: hs_type, [sp+80]: blen, [sp+88]: copied
    mov x23, x0             // conn
    mov x24, x1             // body_out
    mov x25, x2             // max_len
    mov x26, x3             // add_tr

    ldr x9, [x23, #TLS_IS_DTLS]
    mov x27, #4
    mov x10, #12
    cmp x9, #0
    csel x27, x10, x27, ne  // hdr_sz = 4 or 12
    str x27, [sp, #64]
    mov x28, #0             // consecutive CCS counter (H10: max 2)

.Lrhs_hdr_loop:
    ldr x9, [x23, #TLS_RX_LEN]
    ldr x10, [x23, #TLS_RX_POS]
    sub x11, x9, x10        // avail
    cmp x11, x27
    b.hs .Lrhs_have_hdr
    cbz x11, 1f
    mov x14, #TLS_RX_BUF
    add x0, x23, x14
    add x1, x0, x10
    mov x2, x11
    str x11, [sp, #-16]!
    bl pe_memcpy
    ldr x11, [sp], #16
1:  str xzr, [x23, #TLS_RX_POS]
    str x11, [x23, #TLS_RX_LEN]
2:  mov x0, x23
    mov x14, #TLS_RX_BUF
    add x1, x23, x14
    ldr x11, [x23, #TLS_RX_LEN]
    add x1, x1, x11
    mov x2, #18432
    sub x2, x2, x11
    bl tls_recv_record
    cmp x0, #0
    b.lt .Lrhs_err_code
    cmp x1, #0x14           // skip ChangeCipherSpec between HS messages (max 2, H10)
    b.ne 21f
    add x28, x28, #1
    cmp x28, #2
    b.hi .Lrhs_err_unexp
    b 2b
21: mov x28, #0
    cmp x1, #0x15           // peer Alert! (#557)
    b.eq .Lrhs_peer_alert
    cmp x1, #0x16
    b.ne .Lrhs_err_unexp
    ldr x11, [x23, #TLS_RX_LEN]
    add x11, x11, x0
    str x11, [x23, #TLS_RX_LEN]
    b .Lrhs_hdr_loop

.Lrhs_have_hdr:
    mov x14, #TLS_RX_BUF
    add x12, x23, x14
    add x12, x12, x10       // hdr_ptr
    ldrb w28, [x12, #0]     // hs_type
    ldrb w13, [x12, #1]
    ldrb w14, [x12, #2]
    ldrb w15, [x12, #3]
    orr w13, w14, w13, lsl #8
    orr w13, w15, w13, lsl #8 // blen
    cmp x13, x25
    b.hi .Lrhs_err_ovf
    mov x14, #65536
    cmp x13, x14
    b.hi .Lrhs_err_ovf
    str x28, [sp, #72]      // hs_type
    str x13, [sp, #80]      // blen
    str xzr, [sp, #88]      // copied = 0
    cbz x26, 3f
    stp x9, x10, [sp, #-16]!
    cmp x27, #12
    b.ne 29f
    // DTLS RFC 6347 §4.2.6: transcript hashes canonical header with frag_off=0, frag_len=blen
    sub sp, sp, #16
    ldr x14, [x12, #0]
    ldr w15, [x12, #8]
    str x14, [sp, #0]
    str w15, [sp, #8]
    strb wzr, [sp, #6]
    strb wzr, [sp, #7]
    strb wzr, [sp, #8]
    ldrb w14, [sp, #1]
    strb w14, [sp, #9]
    ldrb w14, [sp, #2]
    strb w14, [sp, #10]
    ldrb w14, [sp, #3]
    strb w14, [sp, #11]
    mov x0, x23
    mov x1, sp
    mov x2, #12
    bl tls_tr_append
    add sp, sp, #16
    b 295f
29: mov x0, x23
    mov x1, x12
    mov x2, x27
    bl tls_tr_append
295: ldp x9, x10, [sp], #16
    cmp x0, #0
    b.lt .Lrhs_err_ovf
3:  add x10, x10, x27
    cmp x10, x9
    b.lo 31f
    str xzr, [x23, #TLS_RX_LEN]
    str xzr, [x23, #TLS_RX_POS]
    b .Lrhs_body_loop
31: str x10, [x23, #TLS_RX_POS]

.Lrhs_body_loop:
    ldr x27, [sp, #88]      // copied
    ldr x28, [sp, #80]      // blen
    cmp x27, x28
    b.hs .Lrhs_done
    ldr x9, [x23, #TLS_RX_LEN]
    ldr x10, [x23, #TLS_RX_POS]
    sub x11, x9, x10        // avail
    cbnz x11, 4f
    mov x14, #0             // consecutive CCS counter in body loop (H10)
    str x14, [sp, #-16]!
35: mov x0, x23
    mov x14, #TLS_RX_BUF
    add x1, x23, x14
    mov x2, #18432
    bl tls_recv_record
    cmp x0, #0
    b.lt 36f
    cbz x0, 37f
    cmp x1, #0x14
    b.ne 38f
    ldr x14, [sp]
    add x14, x14, #1
    cmp x14, #2
    b.hi 39f
    str x14, [sp]
    b 35b
36: add sp, sp, #16
    b .Lrhs_err_code
37: add sp, sp, #16
    b .Lrhs_err_io
39: add sp, sp, #16
    b .Lrhs_err_unexp
38: add sp, sp, #16
    cmp x1, #0x15
    b.eq .Lrhs_peer_alert_zero
    cmp x1, #0x16
    b.ne .Lrhs_err_unexp
    str x0, [x23, #TLS_RX_LEN]
    str xzr, [x23, #TLS_RX_POS]
    mov x9, x0
    mov x10, #0
    mov x11, x0
    // Strip 12-byte DTLS continuation fragment header if this is a fragmented DTLS HS message
    ldr x12, [sp, #64]      // hdr_sz (4 or 12)
    cmp x12, #12
    b.ne 4f
    cmp x9, #12
    b.lo 4f
    mov x14, #TLS_RX_BUF
    add x13, x23, x14
    ldrb w14, [x13, #0]
    ldr x15, [sp, #72]      // hs_type
    cmp w14, w15
    b.ne 4f
    ldrb w14, [x13, #1]
    ldrb w15, [x13, #2]
    orr w14, w15, w14, lsl #8
    ldrb w15, [x13, #3]
    orr w14, w15, w14, lsl #8
    cmp x14, x28            // == blen?
    b.ne 4f
    mov x10, #12
    sub x11, x9, #12
    str x10, [x23, #TLS_RX_POS]
4:  sub x12, x28, x27       // rem = blen - copied
    cmp x11, x12
    csel x12, x12, x11, hi  // chunk = min(avail, rem)
    mov x14, #TLS_RX_BUF
    add x13, x23, x14
    add x13, x13, x10
    stp x9, x10, [sp, #-16]!
    stp x12, x13, [sp, #-16]!
    cbz x26, 41f
    mov x0, x23
    mov x1, x13
    mov x2, x12
    bl tls_tr_append
    cmp x0, #0
    b.lt 49f
41: ldp x12, x13, [sp]
    cbz x24, 42f
    add x0, x24, x27
    mov x1, x13
    mov x2, x12
    bl pe_memcpy
42: ldp x12, x13, [sp], #16
    ldp x9, x10, [sp], #16
    add x27, x27, x12
    str x27, [sp, #88]
    add x10, x10, x12
    cmp x10, x9
    b.lo 43f
    str xzr, [x23, #TLS_RX_LEN]
    str xzr, [x23, #TLS_RX_POS]
    b .Lrhs_body_loop
43: str x10, [x23, #TLS_RX_POS]
    b .Lrhs_body_loop
49: add sp, sp, #32
    b .Lrhs_err_ovf

.Lrhs_peer_alert:
    // Alert bytes were written at TLS_RX_BUF + TLS_RX_LEN
    cmp x0, #2
    b.lo .Lrhs_err_io
    mov x14, #TLS_RX_BUF
    add x12, x23, x14
    ldr x11, [x23, #TLS_RX_LEN]
    add x12, x12, x11
    ldrb w9, [x12, #1]      // alert description
    add x0, x9, #1000
    neg x0, x0              // -(1000 + desc)
    b .Lrhs_err_code

.Lrhs_peer_alert_zero:
    cmp x0, #2
    b.lo .Lrhs_err_io
    mov x14, #TLS_RX_BUF
    add x12, x23, x14
    ldrb w9, [x12, #1]
    add x0, x9, #1000
    neg x0, x0
    b .Lrhs_err_code

.Lrhs_done:
    ldr x0, [sp, #80]
    ldr x1, [sp, #72]
    b 9f
.Lrhs_err_ovf:
    mov x0, #TLS_ERR_OVERFLOW
    b .Lrhs_err_code
.Lrhs_err_unexp:
    mov x0, #TLS_ERR_UNEXPECTED
    b .Lrhs_err_code
.Lrhs_err_io:
    mov x0, #TLS_ERR_IO
.Lrhs_err_code:
    mov x1, #0
9:  ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// tls_send_ccs(x0=conn) -> x0=0|<0
tls_send_ccs:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    mov w9, #1
    strb w9, [sp, #16]
    mov x1, #0x14
    add x2, sp, #16
    mov x3, #1
    bl tls_send_record
    ldp x29, x30, [sp], #32
    ret

// tls_send_alert(x0=conn, x1=level, x2=desc)
tls_send_alert:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    strb w1, [sp, #16]
    strb w2, [sp, #17]
    mov x1, #0x15
    add x2, sp, #16
    mov x3, #2
    bl tls_send_record
    ldp x29, x30, [sp], #32
    ret

// tls_fail_alert(x0=conn, x1=err_code) -> x0=err_code (#557)
// Sends the RFC fatal alert matching err_code (-2..-9) unless error was I/O, EAGAIN, or peer alert.
tls_fail_alert:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    mov x23, x0
    mov x24, x1
    // Map err_code to alert desc
    mov x2, #0
    cmn x24, #2             // TLS_ERR_PROTO_VER
    b.ne 1f
    mov x2, #70
    b 8f
1:  cmn x24, #3             // TLS_ERR_HS_FAIL
    b.ne 2f
    mov x2, #40
    b 8f
2:  cmn x24, #4             // TLS_ERR_BAD_MAC
    b.ne 3f
    mov x2, #51             // decrypt_error
    b 8f
3:  cmn x24, #5             // TLS_ERR_OVERFLOW
    b.ne 4f
    mov x2, #22             // record_overflow
    b 8f
4:  cmn x24, #6             // TLS_ERR_DECODE
    b.ne 5f
    mov x2, #50             // decode_error
    b 8f
5:  cmn x24, #7             // TLS_ERR_UNEXPECTED
    b.ne 6f
    mov x2, #10             // unexpected_message
    b 8f
6:  cmn x24, #8             // TLS_ERR_ILLEGAL
    b.ne 7f
    mov x2, #47             // illegal_parameter
    b 8f
7:  cmn x24, #9             // TLS_ERR_INTERNAL
    b.ne 9f
    mov x2, #80             // internal_error
8:  // Ensure record version is initialized before sending alert
    ldr x9, [x23, #TLS_NEG_VER]
    cbnz x9, 81f
    ldr x10, [x23, #TLS_IS_DTLS]
    mov x9, #0x0303
    mov x11, #0xFEFD
    cmp x10, #0
    csel x9, x11, x9, ne
    str x9, [x23, #TLS_NEG_VER]
81: mov x0, x23
    mov x1, #2              // fatal
    bl tls_send_alert
9:  mov x0, x24
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ============================================================================
// 2. TLS 1.3 / DTLS 1.3 Key Schedule (SHA-256 & SHA-384, #683, #155, #685)
// ============================================================================
.Lstr_derived:   .asciz "derived"
.Lstr_chs:       .asciz "c hs traffic"
.Lstr_shs:       .asciz "s hs traffic"
.Lstr_cap:       .asciz "c ap traffic"
.Lstr_sap:       .asciz "s ap traffic"
.Lstr_key:       .asciz "key"
.Lstr_iv:        .asciz "iv"
.Lstr_finished:  .asciz "finished"
.Lstr_traf_upd:  .asciz "traffic upd"
.Lstr_cv_srv:    .asciz "TLS 1.3, server CertificateVerify"
.Lstr_ms:        .asciz "master secret"
.Lstr_ems:       .asciz "extended master secret"
.Lstr_ke:        .asciz "key expansion"
.Lstr_cfin:      .asciz "client finished"
.Lstr_sfin:      .asciz "server finished"
.p2align 2

// tls13_hash_tr(x0=conn, x1=out48) -> x0=hash_len (32 or 48)
tls13_hash_tr:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    str x25, [sp, #32]
    mov x23, x0
    mov x24, x1
    ldr x0, [x23, #TLS_CIPHER]
    bl tls_is_sha384_cipher
    mov x25, x0             // is384
    mov x0, x23
    bl tls_tr_data          // x0=ptr, x1=len
    mov x2, x24
    cbnz x25, 1f
    bl pe_sha256_raw
    mov x0, #32
    b 9f
1:  mov x3, #1              // is384 = 1
    bl pe_sha512_raw
    mov x0, #48
9:  ldr x25, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tls13_set_one_dir(x0=conn, x1=secret, x2=is_write)
// Derives key & 12B iv for one direction, resets seq=0, and invalidates cached AES ctx.
tls13_set_one_dir:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    str x27, [sp, #48]
    mov x23, x0             // conn
    mov x24, x1             // secret
    mov x25, x2             // is_write
    ldr x0, [x23, #TLS_CIPHER]
    bl tls_is_sha384_cipher
    mov x26, x0             // is384
    ldr x9, [x23, #TLS_CIPHER]
    mov x27, #16            // key_len
    mov x10, #0x1303
    cmp x9, x10
    b.eq 1f
    cbz x26, 2f
1:  mov x27, #32            // AES-256-GCM or ChaCha20
2:  // key dst
    add x4, x23, #TLS_WRITE_KEY
    add x9, x23, #TLS_READ_KEY
    cmp x25, #0
    csel x4, x4, x9, ne
    mov x0, x24
    adr x1, .Lstr_key
    mov x2, #0
    mov x3, #0
    mov x5, x27
    mov x6, x26
    bl pe_hkdf_expand_label_ex
    // iv dst (12B)
    add x4, x23, #TLS_WRITE_IV
    add x9, x23, #TLS_READ_IV
    cmp x25, #0
    csel x4, x4, x9, ne
    mov x0, x24
    adr x1, .Lstr_iv
    mov x2, #0
    mov x3, #0
    mov x5, #12
    mov x6, x26
    bl pe_hkdf_expand_label_ex
    // Reset seq & invalidate cached AES schedule
    cbz x25, 3f
    str xzr, [x23, #TLS_WRITE_SEQ]
    mov x14, #TLS_WRITE_AES_CTX
    add x14, x23, x14
    str xzr, [x14, #336]
    b 9f
3:  str xzr, [x23, #TLS_READ_SEQ]
    mov x14, #TLS_READ_AES_CTX
    add x14, x23, x14
    str xzr, [x14, #336]
9:  ldr x27, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tls13_set_keys(x0=conn, x1=c_secret, x2=s_secret)
tls13_set_keys:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    str x25, [sp, #32]
    mov x23, x0
    ldr x9, [x23, #TLS_IS_SERVER]
    cmp x9, #0
    csel x24, x2, x1, ne    // write_secret
    csel x25, x1, x2, ne    // read_secret
    mov x0, x23
    mov x1, x24
    mov x2, #1
    bl tls13_set_one_dir
    mov x0, x23
    mov x1, x25
    mov x2, #0
    bl tls13_set_one_dir
    ldr x25, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tls13_save_app_secrets(x0=conn, x1=c_ap48, x2=s_ap48) (#155)
tls13_save_app_secrets:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    str x25, [sp, #32]
    mov x23, x0
    ldr x9, [x23, #TLS_IS_SERVER]
    cmp x9, #0
    csel x24, x2, x1, ne    // write_ap
    csel x25, x1, x2, ne    // read_ap
    add x14, x23, #TLS_HI_BASE
    add x0, x14, #(TLS_WRITE_AP_SEC - TLS_HI_BASE)
    mov x1, x24
    mov x2, #48
    bl pe_memcpy
    add x14, x23, #TLS_HI_BASE
    add x0, x14, #(TLS_READ_AP_SEC - TLS_HI_BASE)
    mov x1, x25
    mov x2, #48
    bl pe_memcpy
    ldr x25, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tls13_key_update(x0=conn, x1=is_write) (#155)
// RFC 8446 §7.2: application_traffic_secret_{N+1} = HKDF-Expand-Label(secret_N, "traffic upd", "", Hash.length)
tls13_key_update:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    // [sp+48..95]: next_sec(48B)
    mov x23, x0
    mov x24, x1             // is_write
    ldr x0, [x23, #TLS_CIPHER]
    bl tls_is_sha384_cipher
    mov x25, x0             // is384
    mov x26, #32
    mov x9, #48
    cmp x25, #0
    csel x26, x9, x26, ne   // hlen = 32 or 48
    add x14, x23, #TLS_HI_BASE
    add x9, x14, #(TLS_WRITE_AP_SEC - TLS_HI_BASE)
    add x10, x14, #(TLS_READ_AP_SEC - TLS_HI_BASE)
    cmp x24, #0
    csel x0, x9, x10, ne    // sec_ptr
    str x0, [sp, #96]
    adr x1, .Lstr_traf_upd
    mov x2, #0
    mov x3, #0
    add x4, sp, #48
    mov x5, x26
    mov x6, x25
    bl pe_hkdf_expand_label_ex
    ldr x0, [sp, #96]
    add x1, sp, #48
    mov x2, x26
    bl pe_memcpy
    mov x0, x23
    ldr x1, [sp, #96]
    mov x2, x24
    bl tls13_set_one_dir
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// tls13_hs_schedule(x0=conn, x1=shared32) (SHA-256 & SHA-384, #683)
// Stores hs_secret -> TLS_HS_SECRET, c_hs -> TLS_MASTER_SECRET, s_hs -> TLS_S_HS_SECRET
tls13_hs_schedule:
    stp x29, x30, [sp, #-320]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    // [sp+48..95]:   zeros(48B)
    // [sp+96..143]:  empty_hash(48B)
    // [sp+144..191]: early_secret(48B)
    // [sp+192..239]: derived(48B)
    // [sp+240..287]: tr_hash(48B)
    mov x23, x0
    mov x24, x1
    ldr x0, [x23, #TLS_CIPHER]
    bl tls_is_sha384_cipher
    mov x25, x0             // is384
    mov x26, #32
    mov x9, #48
    cmp x25, #0
    csel x26, x9, x26, ne   // hlen = 32 or 48
    add x0, sp, #48
    mov w1, #0
    mov x2, #48
    bl pe_memset
    // empty_hash = HASH("")
    add x0, sp, #48
    mov x1, #0
    add x2, sp, #96
    cbnz x25, 1f
    bl pe_sha256_raw
    b 2f
1:  mov x3, #1
    bl pe_sha512_raw
2:  // early_secret = HMAC(zeros, zeros)
    add x0, sp, #48
    mov x1, x26
    add x2, sp, #48
    mov x3, x26
    add x4, sp, #144
    cbnz x25, 3f
    bl pe_hmac_sha256_raw
    b 4f
3:  bl pe_hmac_sha384_tls
4:  // derived = HKDF-Expand-Label(early_secret, "derived", empty_hash, hlen)
    add x0, sp, #144
    adr x1, .Lstr_derived
    add x2, sp, #96
    mov x3, x26
    add x4, sp, #192
    mov x5, x26
    mov x6, x25
    bl pe_hkdf_expand_label_ex
    // hs_secret = HMAC(derived, shared32) -> conn+TLS_HS_SECRET
    add x0, sp, #192
    mov x1, x26
    mov x2, x24
    mov x3, #32
    add x4, x23, #TLS_HS_SECRET
    cbnz x25, 5f
    bl pe_hmac_sha256_raw
    b 6f
5:  bl pe_hmac_sha384_tls
6:  // tr_hash = HASH(transcript)
    mov x0, x23
    add x1, sp, #240
    bl tls13_hash_tr
    // c_hs_secret -> conn+TLS_MASTER_SECRET
    add x0, x23, #TLS_HS_SECRET
    adr x1, .Lstr_chs
    add x2, sp, #240
    mov x3, x26
    add x4, x23, #TLS_MASTER_SECRET
    mov x5, x26
    mov x6, x25
    bl pe_hkdf_expand_label_ex
    // s_hs_secret -> conn+TLS_S_HS_SECRET
    add x0, x23, #TLS_HS_SECRET
    adr x1, .Lstr_shs
    add x2, sp, #240
    mov x3, x26
    add x14, x23, #TLS_HI_BASE
    add x4, x14, #(TLS_S_HS_SECRET - TLS_HI_BASE)
    mov x5, x26
    mov x6, x25
    bl pe_hkdf_expand_label_ex
    // Activate HS keys
    mov x0, x23
    add x1, x23, #TLS_MASTER_SECRET
    add x14, x23, #TLS_HI_BASE
    add x2, x14, #(TLS_S_HS_SECRET - TLS_HI_BASE)
    bl tls13_set_keys
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #320
    ret

// tls13_finished_mac(x0=conn, x1=base_secret, x2=out48) -> x0=hlen(32 or 48)
tls13_finished_mac:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    // [sp+48..95]: fin_key(48B), [sp+96..143]: tr_hash(48B)
    mov x23, x0
    mov x24, x2
    str x1, [sp, #144]
    ldr x0, [x23, #TLS_CIPHER]
    bl tls_is_sha384_cipher
    mov x25, x0             // is384
    mov x26, #32
    mov x9, #48
    cmp x25, #0
    csel x26, x9, x26, ne   // hlen
    ldr x0, [sp, #144]
    adr x1, .Lstr_finished
    mov x2, #0
    mov x3, #0
    add x4, sp, #48
    mov x5, x26
    mov x6, x25
    bl pe_hkdf_expand_label_ex
    mov x0, x23
    add x1, sp, #96
    bl tls13_hash_tr
    add x0, sp, #48
    mov x1, x26
    add x2, sp, #96
    mov x3, x26
    mov x4, x24
    cbnz x25, 1f
    bl pe_hmac_sha256_raw
    b 2f
1:  bl pe_hmac_sha384_tls
2:  mov x0, x26
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// tls13_app_schedule(x0=conn, x1=c_ap_out48, x2=s_ap_out48)
tls13_app_schedule:
    stp x29, x30, [sp, #-320]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..111]: zeros, [sp+112..159]: empty_hash, [sp+160..207]: derived,
    // [sp+208..255]: master_secret, [sp+256..303]: tr_hash
    mov x23, x0
    mov x24, x1
    mov x25, x2
    ldr x0, [x23, #TLS_CIPHER]
    bl tls_is_sha384_cipher
    mov x26, x0             // is384
    mov x27, #32
    mov x9, #48
    cmp x26, #0
    csel x27, x9, x27, ne   // hlen
    add x0, sp, #64
    mov w1, #0
    mov x2, #48
    bl pe_memset
    add x0, sp, #64
    mov x1, #0
    add x2, sp, #112
    cbnz x26, 1f
    bl pe_sha256_raw
    b 2f
1:  mov x3, #1
    bl pe_sha512_raw
2:  add x0, x23, #TLS_HS_SECRET
    adr x1, .Lstr_derived
    add x2, sp, #112
    mov x3, x27
    add x4, sp, #160
    mov x5, x27
    mov x6, x26
    bl pe_hkdf_expand_label_ex
    add x0, sp, #160
    mov x1, x27
    add x2, sp, #64
    mov x3, x27
    add x4, sp, #208
    cbnz x26, 3f
    bl pe_hmac_sha256_raw
    b 4f
3:  bl pe_hmac_sha384_tls
4:  mov x0, x23
    add x1, sp, #256
    bl tls13_hash_tr
    add x0, sp, #208
    adr x1, .Lstr_cap
    add x2, sp, #256
    mov x3, x27
    mov x4, x24
    mov x5, x27
    mov x6, x26
    bl pe_hkdf_expand_label_ex
    add x0, sp, #208
    adr x1, .Lstr_sap
    add x2, sp, #256
    mov x3, x27
    mov x4, x25
    mov x5, x27
    mov x6, x26
    bl pe_hkdf_expand_label_ex
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #320
    ret

// ============================================================================
// 3. Legacy Key Block & Finished Derivation (Deduplicated #685, EMS/AES-256 #683)
// ============================================================================
// tls_legacy_derive(x0=conn, x1=pms, x2=pms_len)
tls_legacy_derive:
    stp x29, x30, [sp, #-288]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..127]: seed(64B) or session_hash(32/36/48B), [sp+128..255]: key_block(128B)
    mov x23, x0
    mov x24, x1
    mov x25, x2

    // Select client/server destination offsets once (#685):
    //   x27 = c_dir_off (0=write if client, 1=read if server)
    //   For any pair (write_field, read_field):
    //     client writes to write_field, reads from read_field
    //     server writes to read_field (for client_* material), reads from write_field (for server_* material)
    // Invalidate AES caches
    mov x14, #TLS_WRITE_AES_CTX
    add x14, x23, x14
    str xzr, [x14, #336]
    mov x14, #TLS_READ_AES_CTX
    add x14, x23, x14
    str xzr, [x14, #336]

    // Default seed = client_random || server_random
    add x0, sp, #64
    add x1, x23, #TLS_CLIENT_RANDOM
    mov x2, #64
    bl pe_memcpy
    ldr x26, [x23, #TLS_NEG_VER]
    cmp x26, #0x0303
    b.eq .Lld_12
    mov x9, #0xFEFD
    cmp x26, x9
    b.eq .Lld_12
    cmp x26, #0x0300
    b.eq .Lld_ssl3

    // --- TLS 1.0 (0x0301), TLS 1.1 (0x0302), DTLS 1.0 (0xFEFF): PRF10 ---
    ldr x9, [x23, #TLS_FLAGS]
    tst x9, #TLS_FLAG_EMS
    b.eq 10f
    // RFC 7627 Extended Master Secret: MD5(tr) || SHA1(tr) (36B)
    mov x0, x23
    bl tls_tr_data
    add x2, sp, #64
    bl pe_md5_raw
    mov x0, x23
    bl tls_tr_data
    add x2, sp, #80
    bl pe_sha1_raw
    adr x2, .Lstr_ems
    mov x4, #36
    b 11f
10: adr x2, .Lstr_ms
    mov x4, #64
11: mov x0, x24
    mov x1, x25
    add x3, sp, #64
    add x5, x23, #TLS_MASTER_SECRET
    mov x6, #48
    bl pe_tls10_prf
    // key_block seed = server_random || client_random
    add x0, sp, #64
    add x1, x23, #TLS_SERVER_RANDOM
    mov x2, #32
    bl pe_memcpy
    add x0, sp, #96
    add x1, x23, #TLS_CLIENT_RANDOM
    mov x2, #32
    bl pe_memcpy
    add x0, x23, #TLS_MASTER_SECRET
    mov x1, #48
    adr x2, .Lstr_ke
    add x3, sp, #64
    mov x4, #64
    add x5, sp, #128
    mov x6, #104            // 20+20+16+16+16+16
    bl pe_tls10_prf
    // Split c_mac[20], s_mac[20], c_key[16], s_key[16], c_iv[16], s_iv[16] (deduplicated #685!)
    ldr x27, [x23, #TLS_IS_SERVER]
    add x0, x23, #TLS_WRITE_MAC
    add x9, x23, #TLS_READ_MAC
    cmp x27, #0
    csel x0, x9, x0, ne
    add x1, sp, #128
    mov x2, #20
    bl pe_memcpy
    add x0, x23, #TLS_READ_MAC
    add x9, x23, #TLS_WRITE_MAC
    cmp x27, #0
    csel x0, x9, x0, ne
    add x1, sp, #148
    mov x2, #20
    bl pe_memcpy
    add x0, x23, #TLS_WRITE_KEY
    add x9, x23, #TLS_READ_KEY
    cmp x27, #0
    csel x0, x9, x0, ne
    add x1, sp, #168
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #TLS_READ_KEY
    add x9, x23, #TLS_WRITE_KEY
    cmp x27, #0
    csel x0, x9, x0, ne
    add x1, sp, #184
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #TLS_WRITE_IV
    add x9, x23, #TLS_READ_IV
    cmp x27, #0
    csel x0, x9, x0, ne
    add x1, sp, #200
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #TLS_READ_IV
    add x9, x23, #TLS_WRITE_IV
    cmp x27, #0
    csel x0, x9, x0, ne
    add x1, sp, #216
    mov x2, #16
    bl pe_memcpy
    b .Lld_done

.Lld_ssl3:
    mov x0, x24
    mov x1, x25
    add x2, sp, #64
    mov x3, #64
    add x4, x23, #TLS_MASTER_SECRET
    mov x5, #48
    bl pe_ssl3_prf
    add x0, sp, #64
    add x1, x23, #TLS_SERVER_RANDOM
    mov x2, #32
    bl pe_memcpy
    add x0, sp, #96
    add x1, x23, #TLS_CLIENT_RANDOM
    mov x2, #32
    bl pe_memcpy
    add x0, x23, #TLS_MASTER_SECRET
    mov x1, #48
    add x2, sp, #64
    mov x3, #64
    add x4, sp, #128
    mov x5, #72             // 20+20+16+16
    bl pe_ssl3_prf
    ldr x27, [x23, #TLS_IS_SERVER]
    add x0, x23, #TLS_WRITE_MAC
    add x9, x23, #TLS_READ_MAC
    cmp x27, #0
    csel x0, x9, x0, ne
    add x1, sp, #128
    mov x2, #20
    bl pe_memcpy
    add x0, x23, #TLS_READ_MAC
    add x9, x23, #TLS_WRITE_MAC
    cmp x27, #0
    csel x0, x9, x0, ne
    add x1, sp, #148
    mov x2, #20
    bl pe_memcpy
    add x0, x23, #TLS_WRITE_KEY
    add x9, x23, #TLS_READ_KEY
    cmp x27, #0
    csel x0, x9, x0, ne
    add x1, sp, #168
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #TLS_READ_KEY
    add x9, x23, #TLS_WRITE_KEY
    cmp x27, #0
    csel x0, x9, x0, ne
    add x1, sp, #184
    mov x2, #16
    bl pe_memcpy
    add x0, x23, #TLS_RC4_W
    add x1, x23, #TLS_WRITE_KEY
    mov x2, #16
    bl pe_rc4_init
    add x0, x23, #TLS_RC4_R
    add x1, x23, #TLS_READ_KEY
    mov x2, #16
    bl pe_rc4_init
    b .Lld_done

.Lld_12:
    // TLS 1.2 / DTLS 1.2: AES-128-GCM-SHA256 (klen=16, kb=40) or AES-256-GCM-SHA384 (klen=32, kb=72) (#683)
    ldr x0, [x23, #TLS_CIPHER]
    bl tls_is_sha384_cipher
    mov x28, x0             // is384
    ldr x9, [x23, #TLS_FLAGS]
    tst x9, #TLS_FLAG_EMS
    b.eq 20f
    // RFC 7627 Extended Master Secret: session_hash = SHA256(tr) or SHA384(tr)
    mov x0, x23
    add x1, sp, #64
    bl tls13_hash_tr        // returns 32 or 48
    mov x4, x0
    adr x2, .Lstr_ems
    b 21f
20: adr x2, .Lstr_ms
    mov x4, #64
21: mov x0, x24
    mov x1, x25
    add x3, sp, #64
    add x5, x23, #TLS_MASTER_SECRET
    mov x6, #48
    mov x7, x28
    bl pe_tls12_prf_ex
    add x0, sp, #64
    add x1, x23, #TLS_SERVER_RANDOM
    mov x2, #32
    bl pe_memcpy
    add x0, sp, #96
    add x1, x23, #TLS_CLIENT_RANDOM
    mov x2, #32
    bl pe_memcpy
    mov x26, #16
    mov x9, #32
    cmp x28, #0
    csel x26, x9, x26, ne   // key_len = 16 or 32
    lsl x6, x26, #1
    add x6, x6, #8          // kb_len = 40 or 72
    add x0, x23, #TLS_MASTER_SECRET
    mov x1, #48
    adr x2, .Lstr_ke
    add x3, sp, #64
    mov x4, #64
    add x5, sp, #128
    mov x7, x28
    bl pe_tls12_prf_ex
    // Deduplicated split: c_key[klen], s_key[klen], c_iv[4], s_iv[4] (#685)
    ldr x27, [x23, #TLS_IS_SERVER]
    add x0, x23, #TLS_WRITE_KEY
    add x9, x23, #TLS_READ_KEY
    cmp x27, #0
    csel x0, x9, x0, ne
    add x1, sp, #128
    mov x2, x26
    bl pe_memcpy
    add x0, x23, #TLS_READ_KEY
    add x9, x23, #TLS_WRITE_KEY
    cmp x27, #0
    csel x0, x9, x0, ne
    add x1, sp, #128
    add x1, x1, x26
    mov x2, x26
    bl pe_memcpy
    add x10, sp, #128
    add x10, x10, x26, lsl #1 // &c_iv[0]
    ldr w11, [x10, #0]        // c_iv
    ldr w12, [x10, #4]        // s_iv
    add x0, x23, #TLS_WRITE_IV
    add x1, x23, #TLS_READ_IV
    cmp x27, #0
    csel x9, x1, x0, ne       // c_iv dst
    csel x10, x0, x1, ne      // s_iv dst
    str w11, [x9]
    str w12, [x10]

.Lld_done:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #288
    ret

// tls_legacy_fin_data(x0=conn, x1=is_server_fin, x2=out36) -> x0=fin_len(12 or 36)
tls_legacy_fin_data:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    // [sp+48..95]: hash(32, 36, or 48B)
    mov x23, x0
    mov x24, x1
    mov x25, x2
    ldr x26, [x23, #TLS_NEG_VER]
    cmp x26, #0x0303
    b.eq 1f
    mov x9, #0xFEFD
    cmp x26, x9
    b.eq 1f
    // MD5(tr) || SHA1(tr) -> 36 bytes at [sp+48..83]
    mov x0, x23
    bl tls_tr_data
    add x2, sp, #48
    bl pe_md5_raw
    mov x0, x23
    bl tls_tr_data
    add x2, sp, #64
    bl pe_sha1_raw
    cmp x26, #0x0300
    b.eq 2f
    // TLS 1.0/1.1/DTLS 1.0: PRF10(ms, label, md5||sha1, 12)
    adr x2, .Lstr_cfin
    adr x9, .Lstr_sfin
    cmp x24, #0
    csel x2, x9, x2, ne
    add x0, x23, #TLS_MASTER_SECRET
    mov x1, #48
    add x3, sp, #48
    mov x4, #36
    mov x5, x25
    mov x6, #12
    bl pe_tls10_prf
    mov x0, #12
    b 9f
2:  // SSL 3.0 Finished (36B)
    add x0, x23, #TLS_MASTER_SECRET
    mov x1, #48
    add x2, sp, #48
    mov x3, #36
    mov x4, x25
    mov x5, #36
    bl pe_ssl3_prf
    cbz x24, 21f
    ldr x9, [x25, #0]
    mov x10, #0x5352
    eor x9, x9, x10
    str x9, [x25, #0]
21: mov x0, #36
    b 9f
1:  // TLS 1.2 / DTLS 1.2: PRF12 (SHA-256 or SHA-384, #683)
    mov x0, x23
    add x1, sp, #48
    bl tls13_hash_tr        // returns 32 or 48
    mov x26, x0             // hlen
    ldr x0, [x23, #TLS_CIPHER]
    bl tls_is_sha384_cipher
    mov x7, x0              // is384
    adr x2, .Lstr_cfin
    adr x9, .Lstr_sfin
    cmp x24, #0
    csel x2, x9, x2, ne
    add x0, x23, #TLS_MASTER_SECRET
    mov x1, #48
    add x3, sp, #48
    mov x4, x26
    mov x5, x25
    mov x6, #12
    bl pe_tls12_prf_ex
    mov x0, #12
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ============================================================================
// 4. SSL 2.0 Client & Server Handshake (0x0002, Opt-In Only!)
// ============================================================================
// tls_hs_ssl2_client(x0=conn) -> x0=0|<0
tls_hs_ssl2_client:
    stp x29, x30, [sp, #-256]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    // [sp+32..47]: chal16, [sp+48..63]: conn_id16, [sp+64..79]: mk16, [sp+80..239]: scratch
    mov x23, x0
    mov x9, #0x0002
    str x9, [x23, #TLS_NEG_VER]
    add x0, sp, #32
    mov x1, #16
    bl pe_getrandom
    cbnz x0, 8f
    add x24, sp, #80
    mov w9, #1
    strb w9, [x24, #0]
    strb wzr, [x24, #1]
    mov w9, #2
    strb w9, [x24, #2]
    strb wzr, [x24, #3]
    mov w9, #3
    strb w9, [x24, #4]
    strb wzr, [x24, #5]
    strb wzr, [x24, #6]
    strb wzr, [x24, #7]
    mov w9, #16
    strb w9, [x24, #8]
    mov w9, #1
    strb w9, [x24, #9]
    strb wzr, [x24, #10]
    mov w9, #0x80
    strb w9, [x24, #11]
    add x0, x24, #12
    add x1, sp, #32
    mov x2, #16
    bl pe_memcpy
    mov x0, x23
    mov x1, #0x16
    mov x2, x24
    mov x3, #28
    bl tls_send_record
    cmp x0, #0
    b.lt 8f
    mov x0, #2048
    blr x20
    mov x24, x0
    mov x0, x23
    mov x1, x24
    mov x2, #2048
    bl tls_recv_record
    cmp x0, #27
    b.lt 8f
    ldrb w9, [x24, #0]
    cmp w9, #4
    b.ne 8f
    sub x9, x0, #16
    add x0, sp, #48
    add x1, x24, x9
    mov x2, #16
    bl pe_memcpy
    add x0, sp, #64
    mov x1, #16
    bl pe_getrandom
    cbnz x0, 8f
    add x24, sp, #80
    mov w9, #2
    strb w9, [x24, #0]
    mov w9, #1
    strb w9, [x24, #1]
    strb wzr, [x24, #2]
    mov w9, #0x80
    strb w9, [x24, #3]
    strb wzr, [x24, #4]
    mov w9, #16
    strb w9, [x24, #5]
    strb wzr, [x24, #6]
    strb wzr, [x24, #7]
    strb wzr, [x24, #8]
    strb wzr, [x24, #9]
    add x0, x24, #10
    add x1, sp, #64
    mov x2, #16
    bl pe_memcpy
    mov x0, x23
    mov x1, #0x16
    mov x2, x24
    mov x3, #26
    bl tls_send_record
    cmp x0, #0
    b.lt 8f
    add x0, sp, #80
    add x1, sp, #64
    mov x2, #16
    bl pe_memcpy
    mov w9, #'0'
    strb w9, [sp, #96]
    add x0, sp, #97
    add x1, sp, #32
    mov x2, #16
    bl pe_memcpy
    add x0, sp, #113
    add x1, sp, #48
    mov x2, #16
    bl pe_memcpy
    add x0, sp, #80
    mov x1, #49
    add x2, x23, #TLS_READ_KEY
    bl pe_md5_raw
    mov w9, #'1'
    strb w9, [sp, #96]
    add x0, sp, #80
    mov x1, #49
    add x2, x23, #TLS_WRITE_KEY
    bl pe_md5_raw
    add x0, x23, #TLS_RC4_W
    add x1, x23, #TLS_WRITE_KEY
    mov x2, #16
    bl pe_rc4_init
    add x0, x23, #TLS_RC4_R
    add x1, x23, #TLS_READ_KEY
    mov x2, #16
    bl pe_rc4_init
    mov x9, #3
    str x9, [x23, #TLS_ENC_ACTIVE]
    str xzr, [x23, #TLS_WRITE_SEQ]
    str xzr, [x23, #TLS_READ_SEQ]
    mov w9, #3
    strb w9, [sp, #80]
    add x0, sp, #81
    add x1, sp, #48
    mov x2, #16
    bl pe_memcpy
    mov x0, x23
    mov x1, #0x16
    add x2, sp, #80
    mov x3, #17
    bl tls_send_record
    cmp x0, #0
    b.lt 8f
    mov x0, x23
    add x1, sp, #80
    mov x2, #64
    bl tls_recv_record
    cmp x0, #17
    b.ne 8f
    ldrb w9, [sp, #80]
    cmp w9, #5
    b.ne 8f
    add x0, sp, #81
    add x1, sp, #32
    mov x2, #16
    bl pe_ct_memcmp
    cbnz x0, 8f
    mov x0, x23
    add x1, sp, #80
    mov x2, #64
    bl tls_recv_record
    cmp x0, #17
    b.ne 8f
    ldrb w9, [sp, #80]
    cmp w9, #6
    b.ne 8f
    mov x0, #0
    b 9f
8:  mov x0, #TLS_ERR_HS_FAIL
9:  ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #256
    ret

// tls_hs_ssl2_server(x0=conn, x1=ch_body, x2=ch_len) -> x0=0|<0
tls_hs_ssl2_server:
    stp x29, x30, [sp, #-256]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    mov x23, x0
    cmp x2, #16
    b.lo 8f
    sub x9, x2, #16
    add x0, sp, #32
    add x1, x1, x9
    mov x2, #16
    bl pe_memcpy
    add x0, sp, #48
    mov x1, #16
    bl pe_getrandom
    cbnz x0, 8f
    ldr x24, [x23, #TLS_CERT_LEN]
    add x0, x24, #64
    blr x20
    str x0, [sp, #240]
    mov w9, #4
    strb w9, [x0, #0]
    strb wzr, [x0, #1]
    mov w9, #1
    strb w9, [x0, #2]
    strb wzr, [x0, #3]
    mov w9, #2
    strb w9, [x0, #4]
    lsr w9, w24, #8
    strb w9, [x0, #5]
    strb w24, [x0, #6]
    strb wzr, [x0, #7]
    mov w9, #3
    strb w9, [x0, #8]
    strb wzr, [x0, #9]
    mov w9, #16
    strb w9, [x0, #10]
    add x0, x0, #11
    add x1, x23, #TLS_CERT_DER
    mov x2, x24
    bl pe_memcpy
    ldr x9, [sp, #240]
    add x9, x9, #11
    add x9, x9, x24
    mov w10, #1
    strb w10, [x9, #0]
    strb wzr, [x9, #1]
    mov w10, #0x80
    strb w10, [x9, #2]
    add x0, x9, #3
    add x1, sp, #48
    mov x2, #16
    bl pe_memcpy
    mov x0, x23
    mov x1, #0x16
    ldr x2, [sp, #240]
    add x3, x24, #30
    bl tls_send_record
    cmp x0, #0
    b.lt 8f
    mov x0, x23
    add x1, sp, #80
    mov x2, #128
    bl tls_recv_record
    cmp x0, #26
    b.lt 8f
    ldrb w9, [sp, #80]
    cmp w9, #2
    b.ne 8f
    add x0, sp, #64
    add x1, sp, #90
    mov x2, #16
    bl pe_memcpy
    add x0, sp, #80
    add x1, sp, #64
    mov x2, #16
    bl pe_memcpy
    mov w9, #'0'
    strb w9, [sp, #96]
    add x0, sp, #97
    add x1, sp, #32
    mov x2, #16
    bl pe_memcpy
    add x0, sp, #113
    add x1, sp, #48
    mov x2, #16
    bl pe_memcpy
    add x0, sp, #80
    mov x1, #49
    add x2, x23, #TLS_WRITE_KEY
    bl pe_md5_raw
    mov w9, #'1'
    strb w9, [sp, #96]
    add x0, sp, #80
    mov x1, #49
    add x2, x23, #TLS_READ_KEY
    bl pe_md5_raw
    add x0, x23, #TLS_RC4_W
    add x1, x23, #TLS_WRITE_KEY
    mov x2, #16
    bl pe_rc4_init
    add x0, x23, #TLS_RC4_R
    add x1, x23, #TLS_READ_KEY
    mov x2, #16
    bl pe_rc4_init
    mov x9, #3
    str x9, [x23, #TLS_ENC_ACTIVE]
    str xzr, [x23, #TLS_WRITE_SEQ]
    str xzr, [x23, #TLS_READ_SEQ]
    mov x0, x23
    add x1, sp, #80
    mov x2, #64
    bl tls_recv_record
    cmp x0, #17
    b.ne 8f
    ldrb w9, [sp, #80]
    cmp w9, #3
    b.ne 8f
    add x0, sp, #81
    add x1, sp, #48
    mov x2, #16
    bl pe_ct_memcmp
    cbnz x0, 8f
    mov w9, #5
    strb w9, [sp, #80]
    add x0, sp, #81
    add x1, sp, #32
    mov x2, #16
    bl pe_memcpy
    mov x0, x23
    mov x1, #0x16
    add x2, sp, #80
    mov x3, #17
    bl tls_send_record
    cmp x0, #0
    b.lt 8f
    mov w9, #6
    strb w9, [sp, #80]
    add x0, sp, #81
    add x1, sp, #48
    mov x2, #16
    bl pe_memcpy
    mov x0, x23
    mov x1, #0x16
    add x2, sp, #80
    mov x3, #17
    bl tls_send_record
    cmp x0, #0
    b.lt 8f
    mov x0, #0
    b 9f
8:  mov x0, #TLS_ERR_HS_FAIL
9:  ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #256
    ret

// ============================================================================
// 4b. P-256 ECDHE Helpers + Multi-Cert Chain & Multi-Key Server Signing (#89)
// ============================================================================
.p2align 4
.Ltls_p256_g:
    .quad 0xf4a13945d898c296, 0x77037d812deb33a0, 0xf8bce6e563a440f2, 0x6b17d1f2e12c4247
    .quad 0xcbb6406837bf51f5, 0x2bce33576b315ece, 0x8ee7eb4a7c0f9e16, 0x4fe342e2fe1a7f9b
.p2align 2

// tls_p256_pub(x0=priv_be32, x1=out_pub65) -> x0=0|-1
tls_p256_pub:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    mov x23, x0
    mov x24, x1
    add x0, sp, #32
    adr x1, .Ltls_p256_g
    mov x2, #64
    bl pe_memcpy
    str xzr, [sp, #32 + 64]
    add x0, sp, #112
    add x1, sp, #32
    mov x2, x23
    bl p256_scalarmult
    ldr x9, [sp, #112 + 64]
    cbnz x9, 1f
    mov w9, #4
    strb w9, [x24, #0]
    add x0, x24, #1
    add x1, sp, #112
    bl p256_swap32
    add x0, x24, #33
    add x1, sp, #144
    bl p256_swap32
    mov x0, #0
    b 2f
1:  mov x0, #-1
2:  ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// tls_p256_shared(x0=priv_be32, x1=peer_pub65, x2=out_shared32) -> x0=0|-1
tls_p256_shared:
    stp x29, x30, [sp, #-208]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    str x25, [sp, #32]
    mov x23, x0
    mov x24, x1
    mov x25, x2
    ldrb w9, [x24, #0]
    cmp w9, #4
    b.ne 1f
    add x0, sp, #48
    add x1, x24, #1
    bl p256_swap32
    add x0, sp, #80
    add x1, x24, #33
    bl p256_swap32
    str xzr, [sp, #48 + 64]
    add x0, sp, #48
    bl p256_point_valid         // H8: reject invalid-curve P-256 peer points!
    cbz x0, 1f
    add x0, sp, #128
    add x1, sp, #48
    mov x2, x23
    bl p256_scalarmult
    ldr x9, [sp, #128 + 64]
    cbnz x9, 1f
    mov x0, x25
    add x1, sp, #128
    bl p256_swap32
    mov x0, #0
    b 2f
1:  mov x0, #-1
2:  ldr x25, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #208
    ret

// tls_build_cert_msg(x0=conn, x1=out_buf, x2=is_tls13) -> x0=body_len (#89)
// Formats full multi-cert PEM chain (or inline self-signed dev cert) for TLS 1.3 or TLS 1.2.
tls_build_cert_msg:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x23, x0             // conn
    mov x24, x1             // out_buf
    mov x25, x2             // is_tls13

    mov x26, #0             // pos
    cbz x25, 0f
    strb wzr, [x24, #0]     // TLS 1.3 certificate_request_context len = 0
    mov x26, #1
0:  mov x27, x26            // list_len24 offset
    add x26, x26, #3        // list_start

    add x14, x23, #TLS_HI_BASE
    ldr x28, [x14, #(TLS_CHAIN_CNT - TLS_HI_BASE)]
    cbz x28, .Lbcm_single
    ldr x15, [x14, #(TLS_CHAIN_PTR - TLS_HI_BASE)]
    mov x13, #0             // chain_off
1:  cbz x28, .Lbcm_patch
    ldr w12, [x15, x13]     // cert_len (u32)
    add x13, x13, #4
    // Write 24-bit cert_len
    lsr w9, w12, #16
    strb w9, [x24, x26]
    add x26, x26, #1
    lsr w9, w12, #8
    strb w9, [x24, x26]
    add x26, x26, #1
    strb w12, [x24, x26]
    add x26, x26, #1
    stp x15, x13, [sp, #-16]!
    str x12, [sp, #-16]!
    add x0, x24, x26
    add x1, x15, x13
    mov x2, x12
    bl pe_memcpy
    ldr x12, [sp], #16
    ldp x15, x13, [sp], #16
    add x26, x26, x12
    add x13, x13, x12
    cbz x25, 2f
    // TLS 1.3 per-cert extensions len = 0x0000
    strb wzr, [x24, x26]
    add x26, x26, #1
    strb wzr, [x24, x26]
    add x26, x26, #1
2:  sub x28, x28, #1
    b 1b

.Lbcm_single:
    ldr x12, [x23, #TLS_CERT_LEN]
    lsr w9, w12, #16
    strb w9, [x24, x26]
    add x26, x26, #1
    lsr w9, w12, #8
    strb w9, [x24, x26]
    add x26, x26, #1
    strb w12, [x24, x26]
    add x26, x26, #1
    str x12, [sp, #-16]!
    add x0, x24, x26
    add x1, x23, #TLS_CERT_DER
    mov x2, x12
    bl pe_memcpy
    ldr x12, [sp], #16
    add x26, x26, x12
    cbz x25, .Lbcm_patch
    strb wzr, [x24, x26]
    add x26, x26, #1
    strb wzr, [x24, x26]
    add x26, x26, #1

.Lbcm_patch:
    add x9, x27, #3
    sub x10, x26, x9        // list_len = pos - (list_len_off + 3)
    lsr w11, w10, #16
    strb w11, [x24, x27]
    add x27, x27, #1
    lsr w11, w10, #8
    strb w11, [x24, x27]
    add x27, x27, #1
    strb w10, [x24, x27]
    mov x0, x26
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// tls_sign_server_msg(x0=conn, x1=msg, x2=mlen, x3=out_buf, x4=is_tls13) -> x0=(4+sig_len) | -1 (#89)
// Writes: scheme16 || sig_len16 || sig_bytes for Ed25519 (0), ECDSA P-256 (1), or RSA (2).
tls_sign_server_msg:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    str x25, [sp, #32]
    mov x23, x0             // conn
    mov x24, x3             // out_buf
    mov x25, x4             // is_tls13

    add x14, x23, #TLS_HI_BASE
    ldr x9, [x14, #(TLS_KEY_TYPE - TLS_HI_BASE)]
    cbz x9, .Lssm_ed25519
    cmp x9, #1
    b.eq .Lssm_p256
    cmp x9, #2
    b.eq .Lssm_rsa
    mov x0, #-1
    b 9f

.Lssm_ed25519:
    // Scheme 0x0807, sig_len = 64
    mov w9, #0x08
    strb w9, [x24, #0]
    mov w9, #0x07
    strb w9, [x24, #1]
    strb wzr, [x24, #2]
    mov w9, #64
    strb w9, [x24, #3]
    add x0, x23, #TLS_KEY_PRIV
    add x3, x24, #4
    bl pe_ed25519_sign_raw
    mov x0, #68
    b 9f

.Lssm_p256:
    // Scheme 0x0403 (ecdsa_secp256r1_sha256)
    mov w9, #0x04
    strb w9, [x24, #0]
    mov w9, #0x03
    strb w9, [x24, #1]
    add x0, x23, #TLS_KEY_PRIV
    add x3, x24, #4
    bl pe_ecdsa_p256_sign_der
    cmp x0, #0
    b.le 8f
    lsr w9, w0, #8
    strb w9, [x24, #2]
    strb w0, [x24, #3]
    add x0, x0, #4
    b 9f

.Lssm_rsa:
    add x14, x23, #TLS_HI_BASE
    ldr x0, [x14, #(TLS_RSA_KEY_PTR - TLS_HI_BASE)]
    cbz x0, 8f
    add x3, x24, #4
    cbz x25, .Lssm_rsa_pkcs1
    // TLS 1.3: rsa_pss_rsae_sha256 (0x0804)
    mov w9, #0x08
    strb w9, [x24, #0]
    mov w9, #0x04
    strb w9, [x24, #1]
    bl pe_rsa_pss_sha256_sign
    cmp x0, #0
    b.le 8f
    lsr w9, w0, #8
    strb w9, [x24, #2]
    strb w0, [x24, #3]
    add x0, x0, #4
    b 9f
.Lssm_rsa_pkcs1:
    // TLS 1.2: rsa_pkcs1_sha256 (0x0401)
    mov w9, #0x04
    strb w9, [x24, #0]
    mov w9, #0x01
    strb w9, [x24, #1]
    bl pe_rsa_pkcs1_sha256_sign
    cmp x0, #0
    b.le 8f
    lsr w9, w0, #8
    strb w9, [x24, #2]
    strb w0, [x24, #3]
    add x0, x0, #4
    b 9f
8:  mov x0, #-1
9:  ldr x25, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// 4b. X.509 Leaf Cert Parser, SAN/CN Hostname Matcher, Server Sig Verify,
//     Cipher Suite & RFC 8446 §4.1.3 Downgrade Sentinel Validator (C7, H10)
// ============================================================================
.Loid_ed25519_3:  .byte 0x2B,0x65,0x70
.Loid_ecpubkey_7: .byte 0x2A,0x86,0x48,0xCE,0x3D,0x02,0x01
.Loid_p256_8:     .byte 0x2A,0x86,0x48,0xCE,0x3D,0x03,0x01,0x07
.Loid_san_3:      .byte 0x55,0x1D,0x11
.Loid_cn_3:       .byte 0x55,0x04,0x03
.p2align 3
.Ltls_dg_12:      .byte 0x44,0x4F,0x57,0x4E,0x47,0x52,0x44,0x01  // "DOWNGRD\x01"
.Ltls_dg_11:      .byte 0x44,0x4F,0x57,0x4E,0x47,0x52,0x44,0x00  // "DOWNGRD\x00"
.p2align 2

// tls_der_tlv(x0=ptr, x1=end) -> x0=tag (or -1), x1=val_ptr, x2=val_len, x3=next_ptr
tls_der_tlv:
    cmp x0, x1
    b.hs 8f
    ldrb w4, [x0], #1               // tag
    cmp x0, x1
    b.hs 8f
    ldrb w5, [x0], #1               // len byte
    tbnz w5, #7, 1f
    mov x2, x5
    b 3f
1:  and w5, w5, #0x7F               // nbytes
    cbz w5, 8f
    cmp w5, #3
    b.hi 8f
    add x6, x0, x5
    cmp x6, x1
    b.hi 8f
    mov x2, #0
2:  ldrb w7, [x0], #1
    orr x2, x7, x2, lsl #8
    subs w5, w5, #1
    b.ne 2b
3:  sub x6, x1, x0                  // remaining
    cmp x2, x6
    b.hi 8f
    mov x1, x0                      // val_ptr
    add x3, x0, x2                  // next_ptr
    mov x0, x4                      // tag
    ret
8:  mov x0, #-1
    mov x1, #0
    mov x2, #0
    mov x3, #0
    ret

// tls_dns_match(x0=pat, x1=plen, x2=host, x3=hlen) -> x0=1 match, 0 no match
tls_dns_match:
    cbz x1, 8f
    cbz x3, 8f
    // Exact case-insensitive match
    cmp x1, x3
    b.ne 2f
    mov x4, #0
1:  cmp x4, x1
    b.hs 7f
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    sub w7, w5, #'A'
    cmp w7, #25
    b.hi 11f
    orr w5, w5, #0x20
11: sub w7, w6, #'A'
    cmp w7, #25
    b.hi 12f
    orr w6, w6, #0x20
12: cmp w5, w6
    b.ne 8f
    add x4, x4, #1
    b 1b
2:  // Wildcard *.suffix match (single left-most label only)
    cmp x1, #3
    b.lo 8f
    ldrb w5, [x0, #0]
    cmp w5, #'*'
    b.ne 8f
    ldrb w5, [x0, #1]
    cmp w5, #'.'
    b.ne 8f
    // Find first '.' in host
    mov x4, #0
3:  cmp x4, x3
    b.hs 8f
    ldrb w5, [x2, x4]
    cmp w5, #'.'
    b.eq 4f
    add x4, x4, #1
    b 3b
4:  cbz x4, 8f                      // must have non-empty label before '.'
    sub x8, x3, x4                  // host suffix len (starting at '.')
    sub x9, x1, #1                  // pat suffix len (starting at '.')
    cmp x8, x9
    b.ne 8f
    mov x10, #0
5:  cmp x10, x9
    b.hs 7f
    add x11, x10, #1
    ldrb w5, [x0, x11]
    add x11, x4, x10
    ldrb w6, [x2, x11]
    sub w7, w5, #'A'
    cmp w7, #25
    b.hi 51f
    orr w5, w5, #0x20
51: sub w7, w6, #'A'
    cmp w7, #25
    b.hi 52f
    orr w6, w6, #0x20
52: cmp w5, w6
    b.ne 8f
    add x10, x10, #1
    b 5b
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// tls_parse_verify_leaf_cert(x0=der, x1=dlen, x2=host, x3=hlen, x4=out_pub65)
//   -> x0=1 (Ed25519), 2 (P-256), or -1 (invalid cert / unsupported key / hostname mismatch)
tls_parse_verify_leaf_cert:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64]=host, [sp+72]=hlen, [sp+80]=out_pub65, [sp+88]=subj_ptr, [sp+96]=subj_end,
    // [sp+104]=san_ptr, [sp+112]=san_end, [sp+120]=key_type, [sp+128]=tbs_cur, [sp+136]=tbs_end
    str x2, [sp, #64]
    str x3, [sp, #72]
    str x4, [sp, #80]
    str xzr, [sp, #104]
    str xzr, [sp, #112]
    str xzr, [sp, #120]

    // 1. Certificate SEQUENCE
    add x1, x0, x1
    bl tls_der_tlv
    cmp x0, #0x30
    b.ne .Lplc_fail
    // 2. tbsCertificate SEQUENCE
    mov x0, x1
    add x1, x1, x2
    bl tls_der_tlv
    cmp x0, #0x30
    b.ne .Lplc_fail
    mov x23, x1                     // tbs_cur
    add x24, x1, x2                 // tbs_end
    str x24, [sp, #136]

    // Optional [0] version
    mov x0, x23
    mov x1, x24
    bl tls_der_tlv
    cmp x0, #0
    b.lt .Lplc_fail
    cmp x0, #0xA0
    b.ne 1f
    mov x23, x3
    mov x0, x23
    mov x1, x24
    bl tls_der_tlv
1:  // serialNumber (0x02)
    cmp x0, #0x02
    b.ne .Lplc_fail
    // signature (0x30)
    mov x0, x3
    mov x1, x24
    bl tls_der_tlv
    cmp x0, #0x30
    b.ne .Lplc_fail
    // issuer (0x30)
    mov x0, x3
    mov x1, x24
    bl tls_der_tlv
    cmp x0, #0x30
    b.ne .Lplc_fail
    // validity (0x30)
    mov x0, x3
    mov x1, x24
    bl tls_der_tlv
    cmp x0, #0x30
    b.ne .Lplc_fail
    // subject (0x30) -> save [subj_ptr, subj_end)
    mov x0, x3
    mov x1, x24
    bl tls_der_tlv
    cmp x0, #0x30
    b.ne .Lplc_fail
    str x1, [sp, #88]
    add x9, x1, x2
    str x9, [sp, #96]
    // subjectPublicKeyInfo (0x30)
    mov x0, x3
    mov x1, x24
    bl tls_der_tlv
    cmp x0, #0x30
    b.ne .Lplc_fail
    str x3, [sp, #128]              // tbs_cur after SPKI
    mov x25, x1                     // spki_val
    add x26, x1, x2                 // spki_end

    // Inside SPKI: algorithm SEQUENCE (0x30)
    mov x0, x25
    mov x1, x26
    bl tls_der_tlv
    cmp x0, #0x30
    b.ne .Lplc_fail
    mov x27, x3                     // spki_after_alg
    mov x28, x1
    add x25, x1, x2                 // alg_end
    // alg_oid (0x06)
    mov x0, x28
    mov x1, x25
    bl tls_der_tlv
    cmp x0, #0x06
    b.ne .Lplc_fail
    // Check Ed25519 OID (3B: 2B 65 70)
    cmp x2, #3
    b.ne .Lplc_chk_ec
    mov x28, x1
    mov x0, x28
    adr x1, .Loid_ed25519_3
    mov x2, #3
    bl pe_ct_memcmp
    cbnz x0, .Lplc_fail
    // Read subjectPublicKey BIT STRING (0x03), len=33, pad=0
    mov x0, x27
    mov x1, x26
    bl tls_der_tlv
    cmp x0, #0x03
    b.ne .Lplc_fail
    cmp x2, #33
    b.ne .Lplc_fail
    ldrb w9, [x1, #0]
    cbnz w9, .Lplc_fail
    ldr x0, [sp, #80]
    add x1, x1, #1
    mov x2, #32
    bl pe_memcpy
    mov x9, #1
    str x9, [sp, #120]              // key_type = 1 (Ed25519)
    b .Lplc_spki_ok

.Lplc_chk_ec:
    // Check id-ecPublicKey OID (7B) + prime256v1 param OID (8B)
    cmp x2, #7
    b.ne .Lplc_fail
    mov x28, x3                     // alg_next (param OID ptr)
    mov x0, x1
    adr x1, .Loid_ecpubkey_7
    mov x2, #7
    bl pe_ct_memcmp
    cbnz x0, .Lplc_fail
    mov x0, x28
    mov x1, x25
    bl tls_der_tlv
    cmp x0, #0x06
    b.ne .Lplc_fail
    cmp x2, #8
    b.ne .Lplc_fail
    mov x0, x1
    adr x1, .Loid_p256_8
    mov x2, #8
    bl pe_ct_memcmp
    cbnz x0, .Lplc_fail
    // Read subjectPublicKey BIT STRING (0x03), len=66, pad=0, uncompressed 0x04
    mov x0, x27
    mov x1, x26
    bl tls_der_tlv
    cmp x0, #0x03
    b.ne .Lplc_fail
    cmp x2, #66
    b.ne .Lplc_fail
    ldrb w9, [x1, #0]
    cbnz w9, .Lplc_fail
    ldrb w9, [x1, #1]
    cmp w9, #4
    b.ne .Lplc_fail
    ldr x0, [sp, #80]
    add x1, x1, #1
    mov x2, #65
    bl pe_memcpy
    mov x9, #2
    str x9, [sp, #120]              // key_type = 2 (P-256)

.Lplc_spki_ok:
    // If hlen == 0 (empty or IP literal), hostname check is not applicable -> done!
    ldr x9, [sp, #72]
    cbz x9, .Lplc_ok

    // Scan remaining TBS fields for [3] extensions (0xA3)
    ldr x23, [sp, #128]
    ldr x24, [sp, #136]
.Lplc_ext_scan:
    cmp x23, x24
    b.hs .Lplc_chk_host
    mov x0, x23
    mov x1, x24
    bl tls_der_tlv
    cmp x0, #0
    b.lt .Lplc_chk_host
    mov x23, x3
    cmp x0, #0xA3
    b.ne .Lplc_ext_scan
    // Enter [3] -> Extensions SEQUENCE (0x30)
    mov x0, x1
    add x1, x1, x2
    bl tls_der_tlv
    cmp x0, #0x30
    b.ne .Lplc_chk_host
    mov x25, x1                     // exts_cur
    add x26, x1, x2                 // exts_end
.Lplc_ext_lp:
    cmp x25, x26
    b.hs .Lplc_chk_host
    mov x0, x25
    mov x1, x26
    bl tls_der_tlv
    cmp x0, #0x30
    b.ne .Lplc_chk_host
    mov x25, x3
    mov x27, x1                     // ext_cur
    add x28, x1, x2                 // ext_end
    // extnID (0x06)
    mov x0, x27
    mov x1, x28
    bl tls_der_tlv
    cmp x0, #0x06
    b.ne .Lplc_ext_lp
    cmp x2, #3
    b.ne .Lplc_ext_lp
    mov x27, x3
    mov x0, x1
    adr x1, .Loid_san_3
    mov x2, #3
    bl pe_ct_memcmp
    cbnz x0, .Lplc_ext_lp
    // Found SAN! Optional BOOLEAN critical (0x01), then OCTET STRING (0x04)
    mov x0, x27
    mov x1, x28
    bl tls_der_tlv
    cmp x0, #0x01
    b.ne 2f
    mov x0, x3
    mov x1, x28
    bl tls_der_tlv
2:  cmp x0, #0x04
    b.ne .Lplc_chk_host
    str x1, [sp, #104]              // san_ptr
    add x9, x1, x2
    str x9, [sp, #112]              // san_end

.Lplc_chk_host:
    ldr x25, [sp, #104]             // san_ptr
    cbz x25, .Lplc_chk_cn
    ldr x26, [sp, #112]
    mov x0, x25
    mov x1, x26
    bl tls_der_tlv
    cmp x0, #0x30
    b.ne .Lplc_chk_cn
    mov x25, x1                     // gn_cur
    add x26, x1, x2                 // gn_end
    mov x27, #0                     // has_dns_san
.Lplc_san_lp:
    cmp x25, x26
    b.hs .Lplc_san_done
    mov x0, x25
    mov x1, x26
    bl tls_der_tlv
    cmp x0, #0
    b.lt .Lplc_san_done
    mov x25, x3
    cmp x0, #0x82                   // dNSName
    b.ne .Lplc_san_lp
    mov x27, #1
    mov x0, x1
    mov x1, x2
    ldr x2, [sp, #64]
    ldr x3, [sp, #72]
    bl tls_dns_match
    cbnz x0, .Lplc_ok
    b .Lplc_san_lp
.Lplc_san_done:
    cbnz x27, .Lplc_fail            // SAN had dNSName entries and none matched -> fail!

.Lplc_chk_cn:
    // Fallback to Subject CN (OID 2.5.4.3 = 55 04 03)
    ldr x23, [sp, #88]              // subj_cur
    ldr x24, [sp, #96]              // subj_end
.Lplc_rdn_lp:
    cmp x23, x24
    b.hs .Lplc_fail
    mov x0, x23
    mov x1, x24
    bl tls_der_tlv
    cmp x0, #0x31                   // SET
    b.ne .Lplc_fail
    mov x23, x3
    mov x25, x1
    add x26, x1, x2
.Lplc_atv_lp:
    cmp x25, x26
    b.hs .Lplc_rdn_lp
    mov x0, x25
    mov x1, x26
    bl tls_der_tlv
    cmp x0, #0x30                   // SEQUENCE
    b.ne .Lplc_rdn_lp
    mov x25, x3
    mov x27, x1
    add x28, x1, x2
    mov x0, x27
    mov x1, x28
    bl tls_der_tlv
    cmp x0, #0x06
    b.ne .Lplc_atv_lp
    cmp x2, #3
    b.ne .Lplc_atv_lp
    mov x27, x3
    mov x0, x1
    adr x1, .Loid_cn_3
    mov x2, #3
    bl pe_ct_memcmp
    cbnz x0, .Lplc_atv_lp
    mov x0, x27
    mov x1, x28
    bl tls_der_tlv
    cmp x0, #0
    b.lt .Lplc_atv_lp
    mov x0, x1
    mov x1, x2
    ldr x2, [sp, #64]
    ldr x3, [sp, #72]
    bl tls_dns_match
    cbnz x0, .Lplc_ok
    b .Lplc_atv_lp

.Lplc_ok:
    ldr x0, [sp, #120]
    b .Lplc_ret
.Lplc_fail:
    mov x0, #-1
.Lplc_ret:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// tls_verify_server_sig(x0=key_type, x1=pub65, x2=msg, x3=mlen, x4=scheme, x5=sig, x6=sig_len) -> x0=1|0
tls_verify_server_sig:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cmp x0, #1
    b.eq 1f
    cmp x0, #2
    b.eq 2f
    mov x0, #0
    b 9f
1:  mov x9, #0x0807
    cmp x4, x9
    b.ne 8f
    cmp x6, #64
    b.ne 8f
    mov x0, x1
    mov x1, x2
    mov x2, x3
    mov x3, x5
    bl pe_ed25519_verify_raw
    b 9f
2:  mov x9, #0x0403
    cmp x4, x9
    b.ne 8f
    cmp x6, #8
    b.lo 8f
    cmp x6, #80
    b.hi 8f
    mov x0, x1
    mov x1, x2
    mov x2, x3
    mov x3, x5
    mov x4, x6
    bl pe_ecdsa_p256_verify_der
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// tls_check_client_sh(x0=conn, x1=neg_ver) -> x0=0 ok, -1 reject (H10: cipher + downgrade sentinel)
tls_check_client_sh:
    ldr x9, [x0, #TLS_CIPHER]
    cmp x1, #0x0304
    b.eq 1f
    mov x10, #0xFEFC
    cmp x1, x10
    b.eq 1f
    cmp x1, #0x0303
    b.eq 2f
    mov x10, #0xFEFD
    cmp x1, x10
    b.eq 2f
    cmp x1, #0x0300
    b.eq 3f
    // TLS 1.0/1.1 / DTLS 1.0 -> only 0x002F offered
    cmp x9, #0x002F
    b.ne 8f
    b 4f
1:  // TLS 1.3 / DTLS 1.3 -> 0x1301, 0x1302, 0x1303
    mov x10, #0x1301
    cmp x9, x10
    b.eq 4f
    mov x10, #0x1302
    cmp x9, x10
    b.eq 4f
    mov x10, #0x1303
    cmp x9, x10
    b.ne 8f
    b 4f
2:  // TLS 1.2 / DTLS 1.2 -> 0xC02B, 0xC02C, 0xC02F, 0xC030
    mov x10, #0xC02B
    cmp x9, x10
    b.eq 4f
    mov x10, #0xC02C
    cmp x9, x10
    b.eq 4f
    mov x10, #0xC02F
    cmp x9, x10
    b.eq 4f
    mov x10, #0xC030
    cmp x9, x10
    b.ne 8f
    b 4f
3:  // SSL 3.0 -> only 0x0005 offered
    cmp x9, #0x0005
    b.ne 8f
4:  // RFC 8446 §4.1.3 downgrade sentinel check on last 8 bytes of server_random
    ldr x10, [x0, #TLS_MAX_VER]
    ldr x11, [x0, #(TLS_SERVER_RANDOM + 24)]
    adr x12, .Ltls_dg_12
    ldr x13, [x12]                  // DOWNGRD\x01
    adr x12, .Ltls_dg_11
    ldr x14, [x12]                  // DOWNGRD\x00
    // Client offered TLS 1.3 / DTLS 1.3 and negotiated < 1.3?
    cmp x10, #0x0304
    b.eq 5f
    mov x12, #0xFEFC
    cmp x10, x12
    b.ne 6f
5:  cmp x1, #0x0304
    b.eq 7f
    mov x12, #0xFEFC
    cmp x1, x12
    b.eq 7f
    cmp x11, x13
    b.eq 8f
    cmp x11, x14
    b.eq 8f
    b 7f
6:  // Client offered TLS 1.2 / DTLS 1.2 max and negotiated <= 1.1?
    cmp x10, #0x0303
    b.eq 61f
    mov x12, #0xFEFD
    cmp x10, x12
    b.ne 7f
61: cmp x1, #0x0303
    b.eq 7f
    mov x12, #0xFEFD
    cmp x1, x12
    b.eq 7f
    cmp x11, x14
    b.eq 8f
7:  mov x0, #0
    ret
8:  mov x0, #-1
    ret

// ============================================================================
// 5. Client Handshake (ALL 9 VERSIONS)
//    tls_handshake_client(x0=conn, x1=host_cstr) -> x0=0 | <0 (#557)
// ============================================================================
tls_handshake_client:
    sub sp, sp, #960
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // Stack locals:
    // [sp+64..95]:   cli_x25519_priv[32]
    // [sp+96..127]:  cli_x25519_pub[32]
    // [sp+128..199]: peer_pub[72] (32B X25519 or 65B P-256)
    // [sp+208..255]: shared32 / c_ap48
    // [sp+256..303]: s_ap48 / sid32
    // [sp+304..335]: cookie[32] (DTLS HVR)
    // [sp+336]:      cookie_len
    // [sp+344]:      host_cstr
    // [sp+352]:      msg_buf (65536B)
    // [sp+360]:      sni_len (0 or 1..255)
    // [sp+368]:      ks_group (0x001D initially; 0x0017 on HRR)
    // [sp+376]:      hrr_done (0 or 1)
    // [sp+384]:      hrr_group
    // [sp+392]:      hrr_cookie_ptr
    // [sp+400]:      hrr_cookie_len
    // [sp+408]:      ch1_tr_len
    // [sp+416..447]: cli_p256_priv[32]
    // [sp+448..519]: cli_p256_pub[65]
    // [sp+528..583]: tmp56 (IP parse / 52B synthetic message_hash / fin48)
    // [sp+592]:      peer_ks_group (0, 0x001D, or 0x0017)
    // [sp+600..647]: fin_buf48
    mov x23, x0             // conn
    str x1, [sp, #344]

    ldr x9, [x23, #TLS_MAX_VER]
    cmp x9, #0x0002
    b.ne 1f
    mov x0, x23
    bl tls_hs_ssl2_client
    b .Lhc_ret

1:  // Validate SNI hostname (#280): omit if empty or IPv4/IPv6 literal, error if > 255 bytes
    str xzr, [sp, #360]
    ldr x24, [sp, #344]
    cbz x24, 102f
    ldrb w9, [x24]
    cbz w9, 102f
    mov x0, x24
    add x1, sp, #528
    bl pe_parse_ipv4
    cbnz x0, 102f
    mov x0, x24
    add x1, sp, #528
    bl pe_parse_ipv6
    cbnz x0, 102f
    mov x0, x24
    bl pe_strlen
    cmp x0, #255
    b.hi .Lhc_err_int
    str x0, [sp, #360]

102: // Generate client_random[32], sid[32], ephemeral X25519 keypair (fast fixed-base #682!)
    add x0, x23, #TLS_CLIENT_RANDOM
    mov x1, #32
    bl pe_getrandom
    cbnz x0, .Lhc_err_int
    add x0, sp, #256
    mov x1, #32
    bl pe_getrandom
    cbnz x0, .Lhc_err_int
    add x0, sp, #64
    mov x1, #32
    bl pe_getrandom
    cbnz x0, .Lhc_err_int
    add x0, sp, #96
    add x1, sp, #64
    bl pe_x25519_public
    str xzr, [sp, #336]     // cookie_len = 0
    mov x9, #0x001D
    str x9, [sp, #368]      // ks_group = X25519
    str xzr, [sp, #376]     // hrr_done = 0
    str xzr, [sp, #384]     // hrr_group = 0
    str xzr, [sp, #392]     // hrr_cookie_ptr = 0
    str xzr, [sp, #400]     // hrr_cookie_len = 0

    mov x0, #65536
    blr x20
    cbz x0, .Lhc_err_int
    str x0, [sp, #352]      // msg_buf

.Lhc_send_ch:
    ldr x9, [sp, #376]      // hrr_done: keep message_hash(CH1)||HRR transcript on CH2!
    cbnz x9, 103f
    str xzr, [x23, #TLS_TR_LEN]
103: ldr x24, [sp, #352]    // p = msg_buf
    mov x25, #0

    // Determine ClientHello legacy_version
    ldr x9, [x23, #TLS_MAX_VER]
    ldr x10, [x23, #TLS_IS_DTLS]
    cbnz x10, 10f
    mov x11, #0x0303
    cmp x9, #0x0304
    csel x11, x11, x9, eq
    b 11f
10: mov x11, #0xFEFD
    mov x12, #0xFEFC
    cmp x9, x12
    csel x11, x11, x9, eq
11: str x11, [x23, #TLS_NEG_VER]
    lsr w12, w11, #8
    strb w12, [x24, #0]
    strb w11, [x24, #1]
    add x0, x24, #2
    add x1, x23, #TLS_CLIENT_RANDOM
    mov x2, #32
    bl pe_memcpy
    mov x25, #34
    // session_id: 32 bytes for TLS (middlebox compat), 0 for DTLS
    ldr x10, [x23, #TLS_IS_DTLS]
    cbnz x10, 12f
    mov w11, #32
    strb w11, [x24, x25]
    add x25, x25, #1
    add x0, x24, x25
    add x1, sp, #256
    mov x2, #32
    bl pe_memcpy
    add x25, x25, #32
    b 13f
12: strb wzr, [x24, x25]    // sid_len = 0
    add x25, x25, #1
    ldr x11, [sp, #336]     // cookie_len
    strb w11, [x24, x25]
    add x25, x25, #1
    cbz x11, 13f
    add x0, x24, x25
    add x1, sp, #304
    mov x2, x11
    bl pe_memcpy
    add x25, x25, x11
13: // Cipher suites gated by version range (#525, #683):
    //   TLS 1.3 / DTLS 1.3 in range -> 0x1301, 0x1302, 0x1303
    //   TLS 1.2+ / DTLS 1.2+ in range -> 0xC02B, 0xC02C, 0xC02F, 0xC030
    //   Whole range below TLS 1.2 -> 0x002F (and 0x0005 if SSL 3.0 in range)
    mov x26, x25            // cs_len offset
    add x25, x25, #2
    mov x27, x25            // cs_start
    ldr x9, [x23, #TLS_MIN_VER]
    ldr x10, [x23, #TLS_MAX_VER]
    cmp x10, #0x0304
    b.eq 131f
    mov x11, #0xFEFC
    cmp x10, x11
    b.ne 132f
131: // 0x1301, 0x1302, 0x1303
    adr x1, .Lcs_tls13
    add x0, x24, x25
    mov x2, #6
    bl pe_memcpy
    add x25, x25, #6
132: ldr x9, [x23, #TLS_MIN_VER]
    ldr x10, [x23, #TLS_MAX_VER]
    cmp x10, #0x0303
    b.eq 133f
    cmp x10, #0x0304
    b.eq 133f
    mov x11, #0xFEFD
    cmp x10, x11
    b.eq 133f
    mov x11, #0xFEFC
    cmp x10, x11
    b.ne 134f
133: // 0xC02B, 0xC02C, 0xC02F, 0xC030
    adr x1, .Lcs_tls12
    add x0, x24, x25
    mov x2, #8
    bl pe_memcpy
    add x25, x25, #8
134: // Offer 0x002F ONLY if min_ver explicitly includes TLS 1.0/1.1/DTLS 1.0 (never for default 1.2+, #525/#556)
    ldr x9, [x23, #TLS_MIN_VER]
    ldr x10, [x23, #TLS_MAX_VER]
    cmp x10, #0x0300
    b.eq 135f
    cmp x9, #0x0302
    b.ls 1345f
    mov x11, #0xFEFF
    cmp x9, x11
    b.ne 135f
1345: strb wzr, [x24, x25]
    add x25, x25, #1
    mov w12, #0x2F
    strb w12, [x24, x25]
    add x25, x25, #1
135: cmp x9, #0x0300
    b.ne 136f
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w12, #0x05
    strb w12, [x24, x25]
    add x25, x25, #1
136: sub x12, x25, x27
    lsr w13, w12, #8
    strb w13, [x24, x26]
    add x26, x26, #1
    strb w12, [x24, x26]

    // Compression methods: len=1, null=0
    mov w11, #1
    strb w11, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1

    // Extensions (skip for SSL 3.0 only)
    ldr x9, [x23, #TLS_MAX_VER]
    cmp x9, #0x0300
    b.eq .Lhc_ch_ready
    mov x26, x25            // ext_total_len offset
    add x25, x25, #2
    mov x27, x25            // ext_start

    // Ext 0x0000: SNI (#280)
    ldr x11, [sp, #360]
    cbz x11, 138f
    strb wzr, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    add x12, x11, #5
    lsr w13, w12, #8
    strb w13, [x24, x25]
    add x25, x25, #1
    strb w12, [x24, x25]
    add x25, x25, #1
    add x12, x11, #3
    lsr w13, w12, #8
    strb w13, [x24, x25]
    add x25, x25, #1
    strb w12, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    lsr w13, w11, #8
    strb w13, [x24, x25]
    add x25, x25, #1
    strb w11, [x24, x25]
    add x25, x25, #1
    add x0, x24, x25
    ldr x1, [sp, #344]
    mov x2, x11
    str x11, [sp, #-16]!
    bl pe_memcpy
    ldr x11, [sp], #16
    add x25, x25, x11

138: // Ext 0x000A (groups, 10B) + 0x000D (sigalgs, 14B) + 0x000B (ecpf, 6B)
    // + 0x0017 (extended_master_secret, 4B #683) + 0xFF01 (renegotiation_info, 5B #153) = 39B
    adr x1, .Lext_common
    add x0, x24, x25
    mov x2, #39
    bl pe_memcpy
    add x25, x25, #39

    // Ext 0x002B: supported_versions (#152 — emit ALL allowed versions in [min_ver..max_ver]!)
    ldr x9, [x23, #TLS_MAX_VER]
    cmp x9, #0x0304
    b.eq 14f
    mov x10, #0xFEFC
    cmp x9, x10
    b.ne 16f
14: strb wzr, [x24, x25]    // ext_type = 0x002B
    add x25, x25, #1
    mov w11, #0x2B
    strb w11, [x24, x25]
    add x25, x25, #1
    mov x28, x25            // ext_len16 offset
    add x25, x25, #3        // reserve ext_len(2) + list_len(1)
    ldr x10, [x23, #TLS_IS_DTLS]
    adr x11, .Ltls_sv_table
    adr x12, .Ldtls_sv_table
    cmp x10, #0
    csel x11, x12, x11, ne  // table ptr
    mov x12, #4
    mov x13, #3
    cmp x10, #0
    csel x12, x13, x12, ne  // count = 4 (TLS) or 3 (DTLS)
    mov x13, #0             // list_len = 0
141: cbz x12, 143f
    ldrh w14, [x11], #2     // candidate version
    stp x11, x12, [sp, #-16]!
    stp x13, x14, [sp, #-16]!
    ldr x0, [x23, #TLS_MIN_VER]
    ldr x1, [x23, #TLS_MAX_VER]
    mov x2, x14
    bl tls_ver_allowed
    ldp x13, x14, [sp], #16
    ldp x11, x12, [sp], #16
    cbz x0, 142f
    lsr w15, w14, #8
    strb w15, [x24, x25]
    add x25, x25, #1
    strb w14, [x24, x25]
    add x25, x25, #1
    add x13, x13, #2
142: sub x12, x12, #1
    b 141b
143: // Patch ext_len = list_len + 1 and list_len
    add x14, x13, #1
    lsr w15, w14, #8
    strb w15, [x24, x28]
    add x28, x28, #1
    strb w14, [x24, x28]
    add x28, x28, #1
    strb w13, [x24, x28]

15: // Ext 0x0033: key_share (X25519 42B on CH1, or P-256 75B on CH2 after HRR!)
    ldr x9, [sp, #368]
    cmp x9, #0x0017
    b.eq 151f
    adr x1, .Lext_ks_x25519
    add x0, x24, x25
    mov x2, #10
    bl pe_memcpy
    add x25, x25, #10
    add x0, x24, x25
    add x1, sp, #96
    mov x2, #32
    bl pe_memcpy
    add x25, x25, #32
    b 152f
151: adr x1, .Lext_ks_p256
    add x0, x24, x25
    mov x2, #10
    bl pe_memcpy
    add x25, x25, #10
    add x0, x24, x25
    add x1, sp, #448
    mov x2, #65
    bl pe_memcpy
    add x25, x25, #65
152: // Optional TLS 1.3 HRR cookie ext (0x002C)
    ldr x11, [sp, #400]
    cbz x11, 16f
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w12, #0x2C
    strb w12, [x24, x25]
    add x25, x25, #1
    add x12, x11, #2
    lsr w13, w12, #8
    strb w13, [x24, x25]
    add x25, x25, #1
    strb w12, [x24, x25]
    add x25, x25, #1
    lsr w13, w11, #8
    strb w13, [x24, x25]
    add x25, x25, #1
    strb w11, [x24, x25]
    add x25, x25, #1
    add x0, x24, x25
    ldr x1, [sp, #392]
    mov x2, x11
    str x11, [sp, #-16]!
    bl pe_memcpy
    ldr x11, [sp], #16
    add x25, x25, x11

16: // Patch extensions total length
    sub x12, x25, x27
    lsr w13, w12, #8
    strb w13, [x24, x26]
    add x26, x26, #1
    strb w12, [x24, x26]

.Lhc_ch_ready:
    mov x0, x23
    mov x1, #1
    mov x2, x24
    mov x3, x25
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhc_err_code

    // Receive ServerHello (or DTLS HVR=3, or TLS 1.3 HRR)
.Lhc_wait_sh:
    ldr x9, [x23, #TLS_TR_LEN]
    str x9, [sp, #408]      // ch1_tr_len
    mov x0, x23
    mov x1, x24
    mov x2, #65536
    mov x3, #1
    bl tls_recv_hs
    cmp x0, #0
    b.lt .Lhc_err_code
    cmp x1, #3              // DTLS HelloVerifyRequest
    b.ne .Lhc_got_sh
    cmp x0, #3
    b.lo .Lhc_err_dec
    ldrb w11, [x24, #2]
    cmp w11, #32
    b.hi .Lhc_err_dec
    str x11, [sp, #336]
    add x0, sp, #304
    add x1, x24, #3
    mov x2, x11
    bl pe_memcpy
    b .Lhc_send_ch

.Lhc_got_sh:
    cmp x1, #2              // ServerHello
    b.ne .Lhc_err_unexp
    cmp x0, #38
    b.lo .Lhc_err_dec
    mov x25, x0             // sh_len
    ldrb w9, [x24, #0]
    ldrb w10, [x24, #1]
    orr w26, w10, w9, lsl #8 // neg_ver
    add x0, x23, #TLS_SERVER_RANDOM
    add x1, x24, #2
    mov x2, #32
    bl pe_memcpy
    ldrb w11, [x24, #34]    // sid_len
    add x14, x11, #38
    cmp x14, x25
    b.hi .Lhc_err_dec
    add x12, x11, #35       // cipher offset
    ldrb w13, [x24, x12]
    add x14, x12, #1
    ldrb w15, [x24, x14]
    orr w13, w15, w13, lsl #8
    str x13, [x23, #TLS_CIPHER]
    add x12, x12, #3        // skip cipher(2) + comp(1)
    str xzr, [sp, #592]     // peer_ks_group = 0
    str xzr, [sp, #384]     // hrr_group = 0
    add x14, x12, #2
    cmp x14, x25
    b.hi .Lhc_sh_parsed
    add x12, x12, #2        // skip ext_total_len
.Lhc_sh_ext_lp:
    add x14, x12, #4
    cmp x14, x25
    b.hi .Lhc_sh_parsed
    ldrb w9, [x24, x12]
    add x10, x12, #1
    ldrb w10, [x24, x10]
    orr w9, w10, w9, lsl #8 // ext_type
    add x10, x12, #2
    ldrb w11, [x24, x10]
    add x10, x12, #3
    ldrb w10, [x24, x10]
    orr w11, w10, w11, lsl #8 // ext_len
    add x12, x12, #4
    add x14, x12, x11
    cmp x14, x25
    b.hi .Lhc_sh_parsed
    cmp w9, #0x002B         // supported_versions
    b.ne 19f
    cmp w11, #2
    b.lo 21f
    ldrb w9, [x24, x12]
    add x10, x12, #1
    ldrb w10, [x24, x10]
    orr w26, w10, w9, lsl #8
    b 21f
19: cmp w9, #0x0017         // extended_master_secret (#683)
    b.ne 20f
    ldr x10, [x23, #TLS_FLAGS]
    orr x10, x10, #TLS_FLAG_EMS
    str x10, [x23, #TLS_FLAGS]
    b 21f
20: cmp w9, #0x002C         // cookie (TLS 1.3 HRR)
    b.ne 205f
    cmp w11, #2
    b.lo 21f
    ldrb w9, [x24, x12]
    add x10, x12, #1
    ldrb w10, [x24, x10]
    orr w9, w10, w9, lsl #8
    cbz w9, 21f
    add x10, x9, #2
    cmp x10, x11
    b.hi 21f
    stp x12, x11, [sp, #-16]!
    str x9, [sp, #-16]!
    mov x0, x9
    blr x20
    ldr x9, [sp], #16
    cbz x0, 204f
    str x0, [sp, #392 + 16]
    str x9, [sp, #400 + 16]
    ldr x12, [sp, #0]
    add x1, x24, x12
    add x1, x1, #2
    mov x2, x9
    bl pe_memcpy
204: ldp x12, x11, [sp], #16
    b 21f
205: cmp w9, #0x0033        // key_share
    b.ne 21f
    cmp w11, #2
    b.lo 21f
    ldrb w9, [x24, x12]
    add x10, x12, #1
    ldrb w10, [x24, x10]
    orr w9, w10, w9, lsl #8
    cmp w11, #2
    b.ne 206f
    str x9, [sp, #384]      // hrr_group
    b 21f
206: cmp w11, #4
    b.lo 21f
    add x10, x12, #2
    ldrb w13, [x24, x10]
    add x10, x12, #3
    ldrb w10, [x24, x10]
    orr w13, w10, w13, lsl #8
    cmp w9, #0x001D
    b.ne 207f
    cmp w13, #32
    b.ne 21f
    cmp w11, #36
    b.lo 21f
    stp x12, x11, [sp, #-16]!
    add x0, sp, #144        // sp+128 + 16 = peer_pub
    add x1, x24, x12
    add x1, x1, #4
    mov x2, #32
    bl pe_memcpy
    ldp x12, x11, [sp], #16
    mov x9, #0x001D
    str x9, [sp, #592]
    b 21f
207: cmp w9, #0x0017
    b.ne 21f
    cmp w13, #65
    b.ne 21f
    cmp w11, #69
    b.lo 21f
    add x10, x12, #4
    ldrb w14, [x24, x10]
    cmp w14, #4
    b.ne 21f
    stp x12, x11, [sp, #-16]!
    add x0, sp, #144
    add x1, x24, x12
    add x1, x1, #4
    mov x2, #65
    bl pe_memcpy
    ldp x12, x11, [sp], #16
    mov x9, #0x0017
    str x9, [sp, #592]
21: add x12, x12, x11
    b .Lhc_sh_ext_lp

.Lhc_sh_parsed:
    // Enforce version policy [min_ver..max_ver]
    ldr x0, [x23, #TLS_MIN_VER]
    ldr x1, [x23, #TLS_MAX_VER]
    mov x2, x26
    bl tls_ver_allowed
    cbz x0, .Lhc_err_ver
    str x26, [x23, #TLS_NEG_VER]
    // H10: validate ServerHello cipher suite & RFC 8446 §4.1.3 downgrade sentinels
    mov x0, x23
    mov x1, x26
    bl tls_check_client_sh
    cbnz x0, .Lhc_err_ill

    // Check for RFC 8446 HelloRetryRequest (server_random == HRR_MAGIC)
    add x0, x23, #TLS_SERVER_RANDOM
    adr x1, .Ltls_hrr_magic
    mov x2, #32
    bl pe_ct_memcmp
    cbnz x0, .Lhc_not_hrr
    cmp x26, #0x0304
    b.eq 22f
    mov x9, #0xFEFC
    cmp x26, x9
    b.ne .Lhc_err_ill
22: ldr x9, [sp, #376]      // hrr_done
    cbnz x9, .Lhc_err_unexp
    ldr x9, [sp, #384]      // hrr_group
    cmp x9, #0x0017
    b.ne .Lhc_err_ill
    // RFC 8446 §4.4.1 transcript replacement (SHA-256 or SHA-384):
    //   tr = [0xFE, 0x00, 0x00, hlen, HASH(CH1)] || HRR
    mov x0, x23
    bl tls_tr_data
    mov x25, x0             // old tr_ptr
    mov x27, x1             // full_tr_len
    ldr x28, [sp, #408]     // ch1_tr_len
    cmp x27, x28
    b.lo .Lhc_err_int
    sub x27, x27, x28       // hrr_len
    // Hash CH1 (SHA-256 or SHA-384 depending on negotiated HRR cipher!)
    ldr x0, [x23, #TLS_CIPHER]
    bl tls_is_sha384_cipher
    mov x26, x0             // is384
    mov w9, #0xFE
    strb w9, [sp, #528]
    strb wzr, [sp, #529]
    strb wzr, [sp, #530]
    mov x0, x25
    mov x1, x28
    add x2, sp, #532
    cbnz x26, 221f
    mov w9, #32
    strb w9, [sp, #531]
    bl pe_sha256_raw
    mov x28, #36            // msg_hash_len
    b 222f
221: mov w9, #48
    strb w9, [sp, #531]
    mov x3, #1
    bl pe_sha512_raw
    mov x28, #52            // msg_hash_len
222: // Copy HRR bytes to fresh buffer
    mov x0, x27
    blr x20
    cbz x0, .Lhc_err_int
    mov x26, x0
    ldr x9, [sp, #408]
    add x1, x25, x9
    mov x2, x27
    bl pe_memcpy
    str xzr, [x23, #TLS_TR_LEN]
    mov x0, x23
    add x1, sp, #528
    mov x2, x28
    bl tls_tr_append
    cmp x0, #0
    b.lt .Lhc_err_ovf
    mov x0, x23
    mov x1, x26
    mov x2, x27
    bl tls_tr_append
    cmp x0, #0
    b.lt .Lhc_err_ovf
    // Generate ephemeral P-256 keypair for CH2 (unbiased CSPRNG)
    add x0, sp, #416
    mov x1, #32
    bl pe_getrandom
    cbnz x0, .Lhc_err_int
    add x0, sp, #416
    add x1, sp, #448
    bl tls_p256_pub
    cmp x0, #0
    b.lt .Lhc_err_int
    mov x9, #0x0017
    str x9, [sp, #368]
    mov x9, #1
    str x9, [sp, #376]
    b .Lhc_send_ch

.Lhc_not_hrr:
    cmp x26, #0x0304
    b.eq .Lhc_tls13
    mov x9, #0xFEFC
    cmp x26, x9
    b.eq .Lhc_tls13
    b .Lhc_legacy

.Lhc_tls13:
    ldr x9, [sp, #592]      // peer_ks_group
    cbz x9, .Lhc_err_hs
    ldr x10, [sp, #368]
    cmp x9, x10
    b.ne .Lhc_err_ill
    cmp x9, #0x0017
    b.eq 29f
    add x0, sp, #208
    add x1, sp, #64
    add x2, sp, #128
    bl pe_x25519_raw
    cmp x0, #0
    b.lt .Lhc_err_ill           // H8: reject all-zero X25519 shared secret!
    b 295f
29: add x0, sp, #416
    add x1, sp, #128
    add x2, sp, #208
    bl tls_p256_shared
    cmp x0, #0
    b.lt .Lhc_err_ill
295: mov x0, x23
    add x1, sp, #208
    bl tls13_hs_schedule
    mov x9, #3
    str x9, [x23, #TLS_ENC_ACTIVE]
    ldr x9, [x23, #TLS_IS_DTLS]
    cbz x9, 30f
    mov x9, #2
    str x9, [x23, #TLS_WRITE_EPOCH]
    str x9, [x23, #TLS_READ_EPOCH]
30: // C7: Strict TLS 1.3 state machine: EE(8) -> Cert(11) -> CertVerify(15) -> Finished(20)
    str xzr, [sp, #728]         // leaf_key_type = 0
    str xzr, [sp, #736]         // hs_state = 0 (expect EncryptedExtensions)
300: ldr x28, [x23, #TLS_TR_LEN] // pre_tr_len (for CertificateVerify / Finished)
    mov x0, x23
    mov x1, x24
    mov x2, #65536
    mov x3, #1
    bl tls_recv_hs
    cmp x0, #0
    b.lt .Lhc_err_code
    ldr x9, [sp, #736]          // hs_state
    cbz x9, 301f
    cmp x9, #1
    b.eq 302f
    cmp x9, #2
    b.eq 303f
    // State 3: expect Finished(20)
    cmp x1, #20
    b.ne .Lhc_err_unexp
    b 304f
301: // State 0: expect EncryptedExtensions(8)
    cmp x1, #8
    b.ne .Lhc_err_unexp
    mov x9, #1
    str x9, [sp, #736]
    b 300b
302: // State 1: expect Certificate(11)
    cmp x1, #11
    b.ne .Lhc_err_unexp
    // Parse TLS 1.3 Certificate: ctx_len(1) || ctx || list_len(3) || cert_len(3) || leaf_der ...
    cmp x0, #8
    b.lo .Lhc_err_dec
    ldrb w10, [x24, #0]         // ctx_len (must be 0 for server cert)
    cbnz w10, .Lhc_err_ill
    ldrb w11, [x24, #1]
    ldrb w12, [x24, #2]
    ldrb w13, [x24, #3]
    orr w11, w12, w11, lsl #8
    orr w11, w13, w11, lsl #8   // list_len
    add x14, x11, #4
    cmp x14, x0
    b.hi .Lhc_err_dec
    cmp x11, #5
    b.lo .Lhc_err_dec
    ldrb w12, [x24, #4]
    ldrb w13, [x24, #5]
    ldrb w15, [x24, #6]
    orr w12, w13, w12, lsl #8
    orr w12, w15, w12, lsl #8   // leaf_cert_len
    cbz w12, .Lhc_err_dec
    add x15, x12, #5            // 3B cert_len + cert + 2B ext_len
    cmp x15, x11
    b.hi .Lhc_err_dec
    add x0, x24, #7             // leaf_der
    mov x1, x12                 // leaf_len
    ldr x2, [sp, #344]          // host_cstr
    ldr x3, [sp, #360]          // sni_len (0 if IP/empty)
    add x4, sp, #656            // leaf_pub[72]
    bl tls_parse_verify_leaf_cert
    cmp x0, #1
    b.lt .Lhc_err_hs
    str x0, [sp, #728]          // leaf_key_type (1=Ed25519, 2=P-256)
    mov x9, #2
    str x9, [sp, #736]
    b 300b
303: // State 2: expect CertificateVerify(15)
    cmp x1, #15
    b.ne .Lhc_err_unexp
    cmp x0, #4
    b.lo .Lhc_err_dec
    str x0, [sp, #912]          // saved_blen
    ldrb w10, [x24, #0]
    ldrb w11, [x24, #1]
    orr w10, w11, w10, lsl #8   // scheme
    ldrb w12, [x24, #2]
    ldrb w13, [x24, #3]
    orr w12, w13, w12, lsl #8   // sig_len
    add x14, x12, #4
    cmp x14, x0
    b.ne .Lhc_err_dec
    // Build RFC 8446 §4.4.3 content at [sp+752]: 64x0x20 || "TLS 1.3, server CertificateVerify\0" || HASH(tr_before_CV)
    stp x10, x12, [sp, #-16]!
    ldr x27, [x23, #TLS_TR_LEN]
    str x27, [sp, #(920 + 16)]  // post_tr_len
    str x28, [x23, #TLS_TR_LEN] // restore pre_tr_len
    add x0, sp, #(752 + 16)
    mov w1, #0x20
    mov x2, #64
    bl pe_memset
    add x0, sp, #(816 + 16)     // 752 + 64
    adr x1, .Lstr_cv_srv
    mov x2, #34
    bl pe_memcpy
    mov x0, x23
    add x1, sp, #(850 + 16)     // 752 + 98
    bl tls13_hash_tr            // returns 32 or 48
    add x3, x0, #98             // mlen = 130 or 146
    ldr x27, [sp, #(920 + 16)]
    str x27, [x23, #TLS_TR_LEN] // restore post_tr_len
    ldp x4, x6, [sp], #16       // x4=scheme, x6=sig_len
    ldr x0, [sp, #728]          // leaf_key_type
    add x1, sp, #656            // leaf_pub
    add x2, sp, #752            // cv_msg
    add x5, x24, #4             // sig_ptr
    bl tls_verify_server_sig
    cbz x0, .Lhc_err_mac        // invalid CertificateVerify -> decrypt_error!
    mov x9, #3
    str x9, [sp, #736]
    b 300b
304: mov x26, x0             // recv_fin_len
    ldr x27, [x23, #TLS_TR_LEN]
    str x28, [x23, #TLS_TR_LEN]
    mov x0, x23
    add x14, x23, #TLS_HI_BASE
    add x1, x14, #(TLS_S_HS_SECRET - TLS_HI_BASE)
    add x2, sp, #600        // expected verify (32 or 48B)
    bl tls13_finished_mac
    mov x28, x0             // expected fin_len
    str x27, [x23, #TLS_TR_LEN]
    cmp x26, x28
    b.ne .Lhc_err_mac
    mov x0, x24
    add x1, sp, #600
    mov x2, x28
    bl pe_ct_memcmp
    cbnz x0, .Lhc_err_mac
    // Derive application traffic secrets (c_ap -> sp+208, s_ap -> sp+256)
    mov x0, x23
    add x1, sp, #208
    add x2, sp, #256
    bl tls13_app_schedule
    // Send plaintext ChangeCipherSpec (TCP only)
    ldr x9, [x23, #TLS_IS_DTLS]
    cbnz x9, 31f
    str xzr, [x23, #TLS_ENC_ACTIVE]
    mov x0, x23
    bl tls_send_ccs
    mov x9, #3
    str x9, [x23, #TLS_ENC_ACTIVE]
31: // Compute & send encrypted client Finished (using c_hs at TLS_MASTER_SECRET)
    mov x0, x23
    add x1, x23, #TLS_MASTER_SECRET
    add x2, sp, #600
    bl tls13_finished_mac
    mov x3, x0
    mov x0, x23
    mov x1, #20
    add x2, sp, #600
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhc_err_code
    // Save app secrets (#155) & switch to application traffic keys!
    mov x0, x23
    add x1, sp, #208
    add x2, sp, #256
    bl tls13_save_app_secrets
    mov x0, x23
    add x1, sp, #208
    add x2, sp, #256
    bl tls13_set_keys
    ldr x9, [x23, #TLS_IS_DTLS]
    cbz x9, 32f
    mov x9, #3
    str x9, [x23, #TLS_WRITE_EPOCH]
    str x9, [x23, #TLS_READ_EPOCH]
32: mov x0, #0
    b .Lhc_ret

.Lhc_legacy:
    // C7: Strict TLS <=1.2 state machine: Cert(11) -> SKE(12) -> SHD(14)
    mov x27, #0                 // ske_group
    str xzr, [sp, #728]         // leaf_key_type = 0
    str xzr, [sp, #736]         // leg_state = 0 (expect Cert)
.Lhc_leg_rx:
    mov x0, x23
    mov x1, x24
    mov x2, #65536
    mov x3, #1
    bl tls_recv_hs
    cmp x0, #0
    b.lt .Lhc_err_code
    ldr x9, [sp, #736]          // leg_state
    cbz x9, .Lhc_leg_cert
    cmp x9, #1
    b.eq .Lhc_leg_ske
    // State 2: expect ServerHelloDone(14) with blen == 0
    cmp x1, #14
    b.ne .Lhc_err_unexp
    cbnz x0, .Lhc_err_dec
    b .Lhc_leg_cke

.Lhc_leg_cert:
    cmp x1, #11                 // Certificate
    b.ne .Lhc_err_unexp
    cmp x0, #7
    b.lo .Lhc_err_dec
    ldrb w10, [x24, #0]
    ldrb w11, [x24, #1]
    ldrb w12, [x24, #2]
    orr w10, w11, w10, lsl #8
    orr w10, w12, w10, lsl #8   // list_len
    add x14, x10, #3
    cmp x14, x0
    b.hi .Lhc_err_dec
    cmp x10, #4
    b.lo .Lhc_err_dec
    ldrb w11, [x24, #3]
    ldrb w12, [x24, #4]
    ldrb w13, [x24, #5]
    orr w11, w12, w11, lsl #8
    orr w11, w13, w11, lsl #8   // leaf_cert_len
    cbz w11, .Lhc_err_dec
    add x15, x11, #3
    cmp x15, x10
    b.hi .Lhc_err_dec
    add x0, x24, #6             // leaf_der
    mov x1, x11
    ldr x2, [sp, #344]          // host_cstr
    ldr x3, [sp, #360]          // sni_len
    add x4, sp, #656            // leaf_pub
    bl tls_parse_verify_leaf_cert
    cmp x0, #1
    b.lt .Lhc_err_hs
    str x0, [sp, #728]          // leaf_key_type
    mov x9, #1
    str x9, [sp, #736]
    b .Lhc_leg_rx

.Lhc_leg_ske:
    cmp x1, #12                 // ServerKeyExchange
    b.ne .Lhc_err_unexp
    cmp x0, #4
    b.lo .Lhc_err_dec
    str x0, [sp, #912]          // saved_blen
    ldrb w9, [x24, #0]
    cmp w9, #3                  // named_curve
    b.ne .Lhc_err_ill
    ldrb w9, [x24, #1]
    ldrb w10, [x24, #2]
    orr w9, w10, w9, lsl #8     // group
    ldrb w10, [x24, #3]         // pub_len
    cmp w9, #0x001D
    b.ne 35f
    cmp w10, #32
    b.ne .Lhc_err_dec
    cmp x0, #40                 // 36 params + 4 sig hdr
    b.lo .Lhc_err_dec
    add x0, sp, #128
    add x1, x24, #4
    mov x2, #32
    bl pe_memcpy
    mov x27, #0x001D
    mov x28, #36                // params_len
    b 355f
35: cmp w9, #0x0017
    b.ne .Lhc_err_ill
    cmp w10, #65
    b.ne .Lhc_err_dec
    cmp x0, #73                 // 69 params + 4 sig hdr
    b.lo .Lhc_err_dec
    ldrb w11, [x24, #4]
    cmp w11, #4
    b.ne .Lhc_err_dec
    add x0, sp, #128
    add x1, x24, #4
    mov x2, #65
    bl pe_memcpy
    mov x27, #0x0017
    mov x28, #69                // params_len
355: // Verify ServerKeyExchange signature over client_random(32) || server_random(32) || params
    ldr x0, [sp, #912]          // blen
    add x9, x24, x28            // sig_hdr_ptr
    ldrb w10, [x9, #0]
    ldrb w11, [x9, #1]
    orr w10, w11, w10, lsl #8   // scheme
    ldrb w12, [x9, #2]
    ldrb w13, [x9, #3]
    orr w12, w13, w12, lsl #8   // sig_len
    add x14, x28, #4
    add x14, x14, x12
    cmp x14, x0
    b.ne .Lhc_err_dec
    stp x10, x12, [sp, #-16]!
    add x0, sp, #(752 + 16)
    add x1, x23, #TLS_CLIENT_RANDOM
    mov x2, #64                 // client_random || server_random
    bl pe_memcpy
    add x0, sp, #(816 + 16)     // 752 + 64
    mov x1, x24
    mov x2, x28                 // params_len
    bl pe_memcpy
    ldp x4, x6, [sp], #16       // x4=scheme, x6=sig_len
    ldr x0, [sp, #728]          // leaf_key_type
    add x1, sp, #656            // leaf_pub
    add x2, sp, #752            // ske_signed_msg
    add x3, x28, #64            // 64 + params_len
    add x5, x24, x28
    add x5, x5, #4              // sig_ptr
    bl tls_verify_server_sig
    cbz x0, .Lhc_err_mac        // invalid SKE signature -> decrypt_error!
    mov x9, #2
    str x9, [sp, #736]
    b .Lhc_leg_rx

.Lhc_leg_cke:
    cbz x27, .Lhc_err_hs
    cmp x27, #0x0017
    b.eq 36f
    mov w9, #32
    strb w9, [x24, #0]
    add x0, x24, #1
    add x1, sp, #96
    mov x2, #32
    bl pe_memcpy
    mov x0, x23
    mov x1, #16
    mov x2, x24
    mov x3, #33
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhc_err_code
    add x0, sp, #208
    add x1, sp, #64
    add x2, sp, #128
    bl pe_x25519_raw
    cmp x0, #0
    b.lt .Lhc_err_ill           // H8: reject all-zero X25519 shared secret!
    b 37f
36: add x0, sp, #416
    mov x1, #32
    bl pe_getrandom
    cbnz x0, .Lhc_err_int
    add x0, sp, #416
    add x1, sp, #448
    bl tls_p256_pub
    cmp x0, #0
    b.lt .Lhc_err_int
    mov w9, #65
    strb w9, [x24, #0]
    add x0, x24, #1
    add x1, sp, #448
    mov x2, #65
    bl pe_memcpy
    mov x0, x23
    mov x1, #16
    mov x2, x24
    mov x3, #66
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhc_err_code
    add x0, sp, #416
    add x1, sp, #128
    add x2, sp, #208
    bl tls_p256_shared
    cmp x0, #0
    b.lt .Lhc_err_ill
37: mov x0, x23
    add x1, sp, #208
    mov x2, #32
    bl tls_legacy_derive
    mov x0, x23
    bl tls_send_ccs
    cmp x0, #0
    b.lt .Lhc_err_code
    ldr x9, [x23, #TLS_ENC_ACTIVE]
    orr x9, x9, #1
    str x9, [x23, #TLS_ENC_ACTIVE]
    str xzr, [x23, #TLS_WRITE_SEQ]
    ldr x9, [x23, #TLS_IS_DTLS]
    cbz x9, 40f
    mov x9, #1
    str x9, [x23, #TLS_WRITE_EPOCH]
40: mov x0, x23
    mov x1, #0
    add x2, sp, #208
    bl tls_legacy_fin_data
    mov x3, x0
    mov x0, x23
    mov x1, #20
    add x2, sp, #208
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhc_err_code
405: mov x0, x23
    mov x1, x24
    mov x2, #64
    bl tls_recv_record
    cmp x0, #0
    b.lt .Lhc_err_code
    cmp x1, #0x15
    b.eq .Lhc_leg_alert
    cmp x0, #1
    b.lt .Lhc_err_dec
    cmp x1, #0x14
    b.ne .Lhc_err_unexp
    ldr x9, [x23, #TLS_ENC_ACTIVE]
    orr x9, x9, #2
    str x9, [x23, #TLS_ENC_ACTIVE]
    str xzr, [x23, #TLS_READ_SEQ]
    ldr x9, [x23, #TLS_IS_DTLS]
    cbz x9, 41f
    mov x9, #1
    str x9, [x23, #TLS_READ_EPOCH]
41: mov x0, x23
    mov x1, #1
    add x2, sp, #208
    bl tls_legacy_fin_data
    mov x27, x0
    mov x0, x23
    mov x1, x24
    mov x2, #128
    mov x3, #1
    bl tls_recv_hs
    cmp x0, #0
    b.lt .Lhc_err_code
    cmp x0, x27
    b.ne .Lhc_err_mac
    cmp x1, #20
    b.ne .Lhc_err_unexp
    mov x0, x24
    add x1, sp, #208
    mov x2, x27
    bl pe_ct_memcmp
    cbnz x0, .Lhc_err_mac
    mov x0, #0
    b .Lhc_ret

.Lhc_leg_alert:
    cmp x0, #2
    b.lo .Lhc_err_io
    ldrb w9, [x24, #1]
    add x0, x9, #1000
    neg x0, x0
    b .Lhc_ret

.Lhc_err_ver:
    mov x0, #TLS_ERR_PROTO_VER
    b .Lhc_err_code
.Lhc_err_hs:
    mov x0, #TLS_ERR_HS_FAIL
    b .Lhc_err_code
.Lhc_err_mac:
    mov x0, #TLS_ERR_BAD_MAC
    b .Lhc_err_code
.Lhc_err_ovf:
    mov x0, #TLS_ERR_OVERFLOW
    b .Lhc_err_code
.Lhc_err_dec:
    mov x0, #TLS_ERR_DECODE
    b .Lhc_err_code
.Lhc_err_unexp:
    mov x0, #TLS_ERR_UNEXPECTED
    b .Lhc_err_code
.Lhc_err_ill:
    mov x0, #TLS_ERR_ILLEGAL
    b .Lhc_err_code
.Lhc_err_int:
    mov x0, #TLS_ERR_INTERNAL
    b .Lhc_err_code
.Lhc_err_io:    mov x0, #TLS_ERR_IO
.Lhc_err_code:
    mov x1, x0
    mov x0, x23
    bl tls_fail_alert
.Lhc_ret:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #960
    ret

// Static ClientHello / HRR / version tables
.Ltls_hrr_magic:
    .byte 0xCF,0x21,0xAD,0x74,0xE5,0x9A,0x61,0x11,0xBE,0x1D,0x8C,0x02,0x1E,0x65,0xB8,0x91
    .byte 0xC2,0xA2,0x11,0x16,0x7A,0xBB,0x8C,0x5E,0x07,0x9E,0x09,0xE2,0xC8,0xA8,0x33,0x9C
.Lcs_tls13:
    .byte 0x13,0x01, 0x13,0x02, 0x13,0x03
.Lcs_tls12:
    .byte 0xC0,0x2B, 0xC0,0x2C, 0xC0,0x2F, 0xC0,0x30
.Lext_common:
    // 0x000A supported_groups (10B): X25519, P-256
    .byte 0x00,0x0A, 0x00,0x06, 0x00,0x04, 0x00,0x1D, 0x00,0x17
    // 0x000D signature_algorithms (14B): Ed25519, ECDSA-P256-SHA256, RSA-PSS-SHA256, RSA-PKCS1-SHA256
    .byte 0x00,0x0D, 0x00,0x0A, 0x00,0x08, 0x08,0x07, 0x04,0x03, 0x08,0x04, 0x04,0x01
    // 0x000B ec_point_formats (6B): uncompressed
    .byte 0x00,0x0B, 0x00,0x02, 0x01,0x00
    // 0x0017 extended_master_secret (4B) (#683)
    .byte 0x00,0x17, 0x00,0x00
    // 0xFF01 renegotiation_info (5B) (#153)
    .byte 0xFF,0x01, 0x00,0x01, 0x00
.Lext_ks_x25519:
    .byte 0x00,0x33, 0x00,0x26, 0x00,0x24, 0x00,0x1D, 0x00,0x20
.Lext_ks_p256:
    .byte 0x00,0x33, 0x00,0x47, 0x00,0x45, 0x00,0x17, 0x00,0x41
.p2align 1
.Ltls_sv_table:
    .hword 0x0304, 0x0303, 0x0302, 0x0301
.Ldtls_sv_table:
    .hword 0xFEFC, 0xFEFD, 0xFEFF
.p2align 2

// ============================================================================
// 6. Server Handshake (ALL 9 VERSIONS: #89, #153, #154, #155, #556, #557, #682, #683)
//    tls_handshake_server(x0=conn) -> x0=0 | <0
// ============================================================================
tls_handshake_server:
    sub sp, sp, #672
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    // [sp+64..95]:   srv_x25519_priv[32]
    // [sp+96..127]:  srv_x25519_pub[32]
    // [sp+128..159]: cli_x25519_pub[32]
    // [sp+160..207]: shared32 / c_ap48
    // [sp+208..255]: s_ap48 / cli_sid[32]
    // [sp+256]:      cli_sid_len
    // [sp+264]:      has_cli_ks
    // [sp+272]:      cli_has_x25519 (#154)
    // [sp+280]:      hrr_sent (#154)
    // [sp+288]:      has_sv_ext (#556)
    // [sp+296]:      cs_mask (#153)
    // [sp+304]:      msg_buf (65536B, #89)
    // [sp+312..327]: cookie16
    // [sp+336..495]: cv_msg(146B) / ske_msg(100B) / msg_hash(52B) / fin_buf(48B)
    // [sp+496..543]: exp_fin48
    mov x23, x0
    mov x0, #65536
    blr x20
    cbz x0, .Lhs_err_int
    str x0, [sp, #304]
    mov x24, x0
    str xzr, [sp, #280]     // hrr_sent = 0

    // Generate server_random[32] + fast ephemeral X25519 keypair (#682) + DTLS cookie[16]
    add x0, x23, #TLS_SERVER_RANDOM
    mov x1, #32
    bl pe_getrandom
    cbnz x0, .Lhs_err_int
    add x0, sp, #64
    mov x1, #32
    bl pe_getrandom
    cbnz x0, .Lhs_err_int
    add x0, sp, #96
    add x1, sp, #64
    bl pe_x25519_public
    add x0, sp, #312
    mov x1, #16
    bl pe_getrandom
    cbnz x0, .Lhs_err_int

    // For TCP, peek first 2 bytes via buffered tls_tcp_ensure (#156, #687) to detect SSL 2.0 CH!
    ldr x9, [x23, #TLS_IS_DTLS]
    cbnz x9, .Lhs_read_ch
    mov x0, x23
    mov x1, #2
    bl tls_tcp_ensure
    cmp x0, #0
    b.lt .Lhs_err_code
    add x14, x23, #TLS_HI_BASE
    ldr x9,  [x14, #(TLS_RAW_RX_PTR - TLS_HI_BASE)]
    ldr x10, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
    ldrb w11, [x9, x10]
    tst w11, #0x80
    b.eq .Lhs_read_ch       // Standard TLS record: leave bytes in raw_rx_buf for tls_recv_hs!
    // SSL 2.0 ClientHello detected! Enforce opt-in security boundary (0x0002 allowed).
    ldr x0, [x23, #TLS_MIN_VER]
    ldr x1, [x23, #TLS_MAX_VER]
    mov x2, #0x0002
    bl tls_ver_allowed
    cbz x0, .Lhs_err_ver
    mov x9, #0x0002
    str x9, [x23, #TLS_NEG_VER]
    add x14, x23, #TLS_HI_BASE
    ldr x9,  [x14, #(TLS_RAW_RX_PTR - TLS_HI_BASE)]
    ldr x10, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
    ldrb w11, [x9, x10]
    add x12, x10, #1
    ldrb w12, [x9, x12]
    and w11, w11, #0x7F
    orr w25, w12, w11, lsl #8 // ssl2 rec_len
    cmp x25, #4096
    b.hi .Lhs_err_ovf
    mov x0, x23
    add x1, x25, #2
    bl tls_tcp_ensure
    cmp x0, #0
    b.lt .Lhs_err_code
    add x14, x23, #TLS_HI_BASE
    ldr x9,  [x14, #(TLS_RAW_RX_PTR - TLS_HI_BASE)]
    ldr x10, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
    ldr x11, [x14, #(TLS_RAW_RX_LEN - TLS_HI_BASE)]
    mov x0, x24
    add x1, x9, x10
    add x1, x1, #2
    mov x2, x25
    stp x10, x11, [sp, #-16]!
    bl pe_memcpy
    ldp x10, x11, [sp], #16
    add x10, x10, #2
    add x10, x10, x25
    add x14, x23, #TLS_HI_BASE
    cmp x10, x11
    b.lo 01f
    str xzr, [x14, #(TLS_RAW_RX_LEN - TLS_HI_BASE)]
    str xzr, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
    b 02f
01: str x10, [x14, #(TLS_RAW_RX_POS - TLS_HI_BASE)]
02: mov x0, x23
    mov x1, x24
    mov x2, x25
    bl tls_hs_ssl2_server
    b .Lhs_ret

.Lhs_read_ch:
    ldr x9, [sp, #280]      // hrr_sent: DO NOT reset transcript on CH2! (#154)
    cbnz x9, 03f
    str xzr, [x23, #TLS_TR_LEN]
03: mov x0, x23
    mov x1, x24
    mov x2, #65536
    mov x3, #1
    bl tls_recv_hs
    cmp x0, #0
    b.lt .Lhs_err_code
    cmp x1, #1              // ClientHello
    b.ne .Lhs_err_unexp
    cmp x0, #38
    b.lt .Lhs_err_dec
    mov x25, x0             // ch_len

    // Parse ClientHello: [0..1]=legacy_ver, [2..33]=client_random, [34]=sid_len
    ldrb w9, [x24, #0]
    ldrb w10, [x24, #1]
    orr w26, w10, w9, lsl #8 // legacy_ver
    add x0, x23, #TLS_CLIENT_RANDOM
    add x1, x24, #2
    mov x2, #32
    bl pe_memcpy
    ldrb w11, [x24, #34]
    cmp w11, #32
    b.hi .Lhs_err_dec
    str x11, [sp, #256]     // cli_sid_len
    cbz w11, 1f
    add x0, sp, #208
    add x1, x24, #35
    mov x2, x11
    bl pe_memcpy
1:  add x12, x11, #35
    // DTLS cookie check
    ldr x9, [x23, #TLS_IS_DTLS]
    cbz x9, 2f
    cmp x12, x25
    b.hs .Lhs_err_dec
    ldrb w13, [x24, x12]
    add x12, x12, #1
    add x14, x12, x13
    cmp x14, x25
    b.hi .Lhs_err_dec
    cbnz w13, 15f
    str x26, [x23, #TLS_NEG_VER]
    add x14, sp, #336
    lsr w15, w26, #8
    strb w15, [x14, #0]
    strb w26, [x14, #1]
    mov w15, #16
    strb w15, [x14, #2]
    add x0, x14, #3
    add x1, sp, #312
    mov x2, #16
    bl pe_memcpy
    mov x0, x23
    mov x1, #3              // HelloVerifyRequest
    add x2, sp, #336
    mov x3, #19
    mov x4, #0
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err_code
    b .Lhs_read_ch
15: add x12, x12, x13

2:  // Parse cipher_suites into cs_mask bitmask (#153)
    //   bit 0: 0x1301, bit 1: 0x1302, bit 2: 0x1303
    //   bit 3: 0xC02B, bit 4: 0xC02C, bit 5: 0xC02F, bit 6: 0xC030
    //   bit 7: 0x002F, bit 8: 0x0005, bit 9: 0x00FF (SCSV -> TLS_FLAG_HAS_RI)
    add x14, x12, #2
    cmp x14, x25
    b.hi .Lhs_err_dec
    ldrb w9, [x24, x12]
    add x10, x12, #1
    ldrb w10, [x24, x10]
    orr w9, w10, w9, lsl #8 // cs_len
    add x12, x12, #2
    tst x9, #1
    b.ne .Lhs_err_dec
    add x14, x12, x9
    cmp x14, x25
    b.hi .Lhs_err_dec
    mov x13, #0             // cs_mask
    mov x15, x12            // cursor
    // Clear per-CH flags (preserve TLS_FLAG_SHARED_FD!)
    ldr x10, [x23, #TLS_FLAGS]
    and x10, x10, #TLS_FLAG_SHARED_FD
    str x10, [x23, #TLS_FLAGS]
20: cmp x15, x14
    b.hs 21f
    ldrb w10, [x24, x15]
    add x11, x15, #1
    ldrb w11, [x24, x11]
    orr w10, w11, w10, lsl #8
    add x15, x15, #2
    mov w11, #0x1301
    cmp w10, w11
    b.ne 201f
    orr x13, x13, #(1 << 0)
    b 20b
201:
    mov w11, #0x1302
    cmp w10, w11
    b.ne 202f
    orr x13, x13, #(1 << 1)
    b 20b
202:
    mov w11, #0x1303
    cmp w10, w11
    b.ne 203f
    orr x13, x13, #(1 << 2)
    b 20b
203:
    mov w11, #0xC02B
    cmp w10, w11
    b.ne 204f
    orr x13, x13, #(1 << 3)
    b 20b
204:
    mov w11, #0xC02C
    cmp w10, w11
    b.ne 205f
    orr x13, x13, #(1 << 4)
    b 20b
205:
    mov w11, #0xC02F
    cmp w10, w11
    b.ne 206f
    orr x13, x13, #(1 << 5)
    b 20b
206:
    mov w11, #0xC030
    cmp w10, w11
    b.ne 207f
    orr x13, x13, #(1 << 6)
    b 20b
207:
    mov w11, #0x002F
    cmp w10, w11
    b.ne 208f
    orr x13, x13, #(1 << 7)
    b 20b
208:
    mov w11, #0x0005
    cmp w10, w11
    b.ne 209f
    orr x13, x13, #(1 << 8)
    b 20b
209:
    mov w11, #0x00FF
    cmp w10, w11
    b.ne 20b
    orr x13, x13, #(1 << 9)
    ldr x11, [x23, #TLS_FLAGS]
    orr x11, x11, #TLS_FLAG_HAS_RI
    str x11, [x23, #TLS_FLAGS]
    b 20b
21: str x13, [sp, #296]     // cs_mask
    mov x12, x14            // past cipher_suites
    str xzr, [sp, #264]     // has_cli_ks = 0
    str xzr, [sp, #272]     // cli_has_x25519 = 0
    str xzr, [sp, #288]     // has_sv_ext = 0
    mov x27, #0             // best_ver = 0
    mov x28, #0             // best_rank = 0

    cmp x12, x25
    b.hs .Lhs_ch_done
    ldrb w9, [x24, x12]     // comp_len
    add x12, x12, #1
    add x12, x12, x9
    add x14, x12, #2
    cmp x14, x25
    b.hi .Lhs_ch_done
    add x12, x12, #2        // skip ext_total_len

.Lhs_ext_lp:
    add x14, x12, #4
    cmp x14, x25
    b.hi .Lhs_ch_done
    ldrb w9, [x24, x12]
    add x10, x12, #1
    ldrb w10, [x24, x10]
    orr w9, w10, w9, lsl #8 // ext_type
    add x10, x12, #2
    ldrb w11, [x24, x10]
    add x10, x12, #3
    ldrb w10, [x24, x10]
    orr w11, w10, w11, lsl #8 // ext_len
    add x12, x12, #4
    add x14, x12, x11
    cmp x14, x25
    b.hi .Lhs_ch_done

    cmp w9, #0x002B         // supported_versions (#556)
    b.ne 24f
    mov x10, #1
    str x10, [sp, #288]     // has_sv_ext = 1
    cbz w11, 28f
    mov x14, #1
22: add x15, x14, #2
    cmp x15, x11
    b.hi 28f
    add x15, x12, x14
    ldrb w9, [x24, x15]
    add x15, x15, #1
    ldrb w10, [x24, x15]
    orr w9, w10, w9, lsl #8
    stp x12, x11, [sp, #-16]!
    stp x14, x9, [sp, #-16]!
    ldr x0, [x23, #TLS_MIN_VER]
    ldr x1, [x23, #TLS_MAX_VER]
    mov x2, x9
    bl tls_ver_allowed
    cbz x0, 23f
    ldr x0, [sp, #8]
    bl tls_ver_rank
    cmp x0, x28
    b.ls 23f
    mov x28, x0
    ldr x27, [sp, #8]
23: ldp x14, x9, [sp], #16
    ldp x12, x11, [sp], #16
    add x14, x14, #2
    b 22b

24: cmp w9, #0x000A         // supported_groups (#154: look for X25519 = 0x001D)
    b.ne 245f
    cmp w11, #4
    b.lo 28f
    mov x14, #2
241: add x15, x14, #2
    cmp x15, x11
    b.hi 28f
    add x15, x12, x14
    ldrb w9, [x24, x15]
    add x15, x15, #1
    ldrb w10, [x24, x15]
    orr w9, w10, w9, lsl #8
    cmp w9, #0x001D
    b.ne 242f
    mov x10, #1
    str x10, [sp, #272]     // cli_has_x25519 = 1
    b 28f
242: add x14, x14, #2
    b 241b

245: mov w10, #0xFF01       // renegotiation_info (#153)
    cmp w9, w10
    b.ne 246f
    ldr x10, [x23, #TLS_FLAGS]
    orr x10, x10, #TLS_FLAG_HAS_RI
    str x10, [x23, #TLS_FLAGS]
    b 28f

246: cmp w9, #0x0017        // extended_master_secret (#683)
    b.ne 25f
    ldr x10, [x23, #TLS_FLAGS]
    orr x10, x10, #TLS_FLAG_EMS
    str x10, [x23, #TLS_FLAGS]
    b 28f

25: cmp w9, #0x0033         // key_share
    b.ne 28f
    cmp w11, #6
    b.lo 28f
    mov x14, #2
26: add x15, x14, #4
    cmp x15, x11
    b.hi 28f
    add x15, x12, x14
    ldrb w9, [x24, x15]
    add x15, x15, #1
    ldrb w10, [x24, x15]
    orr w9, w10, w9, lsl #8
    add x15, x15, #1
    ldrb w13, [x24, x15]
    add x15, x15, #1
    ldrb w10, [x24, x15]
    orr w13, w10, w13, lsl #8
    add x14, x14, #4
    add x15, x14, x13
    cmp x15, x11
    b.hi 28f
    cmp w9, #0x001D
    b.ne 27f
    cmp w13, #32
    b.ne 27f
    stp x12, x11, [sp, #-16]!
    stp x14, x13, [sp, #-16]!
    add x0, sp, #160        // sp+128 + 32 = cli_x25519_pub
    add x1, x24, x12
    add x1, x1, x14
    mov x2, #32
    bl pe_memcpy
    ldp x14, x13, [sp], #16
    ldp x12, x11, [sp], #16
    mov x9, #1
    str x9, [sp, #264]      // has_cli_ks = 1
    b 28f
27: add x14, x14, x13
    b 26b
28: add x12, x12, x11
    b .Lhs_ext_lp

.Lhs_ch_done:
    // Version negotiation (#556):
    // If supported_versions was present, ONLY best_ver from it may be used.
    // If absent, negotiate min(capped(legacy_ver), server_max_ver) within [srv_min..srv_max]!
    ldr x9, [sp, #288]      // has_sv_ext
    cbnz x9, 289f
    // Cap legacy_ver at TLS 1.2 (0x0303) or DTLS 1.2 (0xFEFD)
    ldr x10, [x23, #TLS_IS_DTLS]
    cbnz x10, 282f
    // TCP/TLS: legacy_ver > 0x0303 -> cap to 0x0303
    mov x0, x26
    bl tls_ver_rank
    mov x11, x0             // r_leg
    cbz x11, 281f
    cmp x11, #6
    b.hi 289f               // wrong family
    cmp x11, #5
    b.ls 283f
    mov x26, #0x0303
    mov x11, #5
    b 283f
281: // Unknown > 0x0303 version (e.g. 0x0305) -> treat as 0x0303 if >= 0x0304
    cmp x26, #0x0304
    b.lo 289f
    cmp x26, #0x0400
    b.hs 289f
    mov x26, #0x0303
    mov x11, #5
    b 283f
282: // DTLS: rank 7..9, cap at DTLS 1.2 (rank 8)
    mov x0, x26
    bl tls_ver_rank
    mov x11, x0
    cmp x11, #7
    b.lo 289f
    cmp x11, #9
    b.hi 289f
    cmp x11, #8
    b.ls 283f
    mov x26, #0xFEFD
    mov x11, #8
283: // Cap by server max_ver: if r_leg > r_max, use srv_max!
    ldr x0, [x23, #TLS_MAX_VER]
    bl tls_ver_rank
    cmp x11, x0
    b.ls 284f
    ldr x26, [x23, #TLS_MAX_VER]
284: // Check if resulting x26 is allowed by [srv_min..srv_max]
    ldr x0, [x23, #TLS_MIN_VER]
    ldr x1, [x23, #TLS_MAX_VER]
    mov x2, x26
    bl tls_ver_allowed
    cbz x0, 289f
    mov x27, x26

289: cbnz x27, 29f
    str xzr, [x23, #TLS_NEG_VER]
    b .Lhs_err_ver
29: str x27, [x23, #TLS_NEG_VER]
    cmp x27, #0x0304
    b.eq .Lhs_srv_tls13
    mov x9, #0xFEFC
    cmp x27, x9
    b.eq .Lhs_srv_tls13
    b .Lhs_srv_legacy

    // --- SERVER TLS 1.3 (0x0304) & DTLS 1.3 (0xFEFC) ---
.Lhs_srv_tls13:
    // Select cipher strictly from client's offered cipher_suites (#153, #683)
    ldr x13, [sp, #296]     // cs_mask
    mov x9, #0x1301
    tst x13, #(1 << 0)
    b.ne 291f
    mov x9, #0x1302
    tst x13, #(1 << 1)
    b.ne 291f
    mov x9, #0x1303
    tst x13, #(1 << 2)
    b.ne 291f
    b .Lhs_err_hs           // No mutual TLS 1.3 cipher -> alert 40!
291: str x9, [x23, #TLS_CIPHER]

    // Check if client sent X25519 key_share; if not, try HelloRetryRequest (#154)!
    ldr x9, [sp, #264]      // has_cli_ks
    cbnz x9, .Lhs_t13_sh
    ldr x9, [sp, #280]      // hrr_sent
    cbnz x9, .Lhs_err_hs    // Already sent HRR and still no X25519 -> fail!
    ldr x9, [sp, #272]      // cli_has_x25519
    cbz x9, .Lhs_err_hs     // Client does not support X25519 -> alert 40!

    // RFC 8446 §4.4.1 HRR transcript replacement: [0xFE, 0, 0, hlen, HASH(CH1)]
    mov x0, x23
    add x1, sp, #340
    bl tls13_hash_tr        // returns 32 or 48
    mov x28, x0             // hlen
    mov w9, #0xFE
    strb w9, [sp, #336]
    strb wzr, [sp, #337]
    strb wzr, [sp, #338]
    strb w28, [sp, #339]
    str xzr, [x23, #TLS_TR_LEN]
    mov x0, x23
    add x1, sp, #336
    add x2, x28, #4
    bl tls_tr_append
    cmp x0, #0
    b.lt .Lhs_err_ovf

    // Build HRR ServerHello in x24
    ldr x9, [x23, #TLS_IS_DTLS]
    mov w10, #0x03
    mov w11, #0x03
    cbz x9, 292f
    mov w10, #0xFE
    mov w11, #0xFD
292: strb w10, [x24, #0]
    strb w11, [x24, #1]
    add x0, x24, #2
    adr x1, .Ltls_hrr_magic
    mov x2, #32
    bl pe_memcpy
    mov x25, #34
    ldr x11, [sp, #256]     // cli_sid_len
    strb w11, [x24, x25]
    add x25, x25, #1
    cbz x11, 293f
    add x0, x24, x25
    add x1, sp, #208
    mov x2, x11
    bl pe_memcpy
    add x25, x25, x11
293: ldr x9, [x23, #TLS_CIPHER]
    lsr w10, w9, #8
    strb w10, [x24, x25]
    add x25, x25, #1
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]    // comp = 0
    add x25, x25, #1
    // HRR extensions (12B): 00 2B 00 02 <neg_ver> + 00 33 00 02 00 1D
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #12
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #0x2B
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #2
    strb w9, [x24, x25]
    add x25, x25, #1
    lsr w9, w27, #8
    strb w9, [x24, x25]
    add x25, x25, #1
    strb w27, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #0x33
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #2
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #0x1D
    strb w9, [x24, x25]
    add x25, x25, #1
    mov x0, x23
    mov x1, #2
    mov x2, x24
    mov x3, x25
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err_code
    // Send 1 plaintext ChangeCipherSpec (TCP only)
    ldr x9, [x23, #TLS_IS_DTLS]
    cbnz x9, 294f
    mov x0, x23
    bl tls_send_ccs
294: mov x9, #1
    str x9, [sp, #280]      // hrr_sent = 1
    b .Lhs_read_ch

.Lhs_t13_sh:
    // Build TLS 1.3 ServerHello in x24 using chosen cipher (#153)
    ldr x9, [x23, #TLS_IS_DTLS]
    mov w10, #0x03
    mov w11, #0x03
    cbz x9, 30f
    mov w10, #0xFE
    mov w11, #0xFD
30: strb w10, [x24, #0]
    strb w11, [x24, #1]
    add x0, x24, #2
    add x1, x23, #TLS_SERVER_RANDOM
    mov x2, #32
    bl pe_memcpy
    mov x25, #34
    ldr x11, [sp, #256]
    strb w11, [x24, x25]
    add x25, x25, #1
    cbz x11, 31f
    add x0, x24, x25
    add x1, sp, #208
    mov x2, x11
    bl pe_memcpy
    add x25, x25, x11
31: ldr x9, [x23, #TLS_CIPHER]
    lsr w10, w9, #8
    strb w10, [x24, x25]
    add x25, x25, #1
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    // Extensions (46B): 00 2B 00 02 <neg_ver> + 00 33 00 24 00 1D 00 20 <srv_pub32>
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #46
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #0x2B
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #2
    strb w9, [x24, x25]
    add x25, x25, #1
    lsr w9, w27, #8
    strb w9, [x24, x25]
    add x25, x25, #1
    strb w27, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #0x33
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #0x24
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #0x1D
    strb w9, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w9, #0x20
    strb w9, [x24, x25]
    add x25, x25, #1
    add x0, x24, x25
    add x1, sp, #96
    mov x2, #32
    bl pe_memcpy
    add x25, x25, #32
    mov x0, x23
    mov x1, #2
    mov x2, x24
    mov x3, x25
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err_code
    // Send plaintext ChangeCipherSpec (TCP only, and ONLY if not already sent after HRR!)
    ldr x9, [x23, #TLS_IS_DTLS]
    cbnz x9, 32f
    ldr x9, [sp, #280]      // hrr_sent
    cbnz x9, 32f
    mov x0, x23
    bl tls_send_ccs
32: // Compute X25519 shared secret + derive HS keys + enable encryption!
    add x0, sp, #160
    add x1, sp, #64
    add x2, sp, #128
    bl pe_x25519_raw
    cmp x0, #0
    b.lt .Lhs_err_ill           // H8: reject all-zero X25519 shared secret!
    mov x0, x23
    add x1, sp, #160
    bl tls13_hs_schedule
    mov x9, #3
    str x9, [x23, #TLS_ENC_ACTIVE]
    ldr x9, [x23, #TLS_IS_DTLS]
    cbz x9, 33f
    mov x9, #2
    str x9, [x23, #TLS_WRITE_EPOCH]
    str x9, [x23, #TLS_READ_EPOCH]
33: // 1. EncryptedExtensions (type 8, 2B: 00 00)
    strh wzr, [x24]
    mov x0, x23
    mov x1, #8
    mov x2, x24
    mov x3, #2
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err_code
    // 2. Certificate (type 11, full chain #89)
    mov x0, x23
    mov x1, x24
    mov x2, #1              // is_tls13 = 1
    bl tls_build_cert_msg
    mov x3, x0
    mov x0, x23
    mov x1, #11
    mov x2, x24
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err_code
    // 3. CertificateVerify (type 15: Ed25519, ECDSA P-256, or RSA-PSS-SHA256 #89)
    add x0, sp, #336
    mov w1, #0x20
    mov x2, #64
    bl pe_memset
    add x0, sp, #400        // 336 + 64
    adr x1, .Lstr_cv_srv
    mov x2, #34
    bl pe_memcpy
    mov x0, x23
    add x1, sp, #434        // 336 + 98
    bl tls13_hash_tr        // returns 32 or 48
    add x2, x0, #98         // mlen = 130 or 146
    mov x0, x23
    add x1, sp, #336
    mov x3, x24
    mov x4, #1              // is_tls13 = 1
    bl tls_sign_server_msg
    cmp x0, #0
    b.lt .Lhs_err_int
    mov x3, x0
    mov x0, x23
    mov x1, #15
    mov x2, x24
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err_code
    // 4. Server Finished (type 20, 32 or 48B)
    mov x0, x23
    add x14, x23, #TLS_HI_BASE
    add x1, x14, #(TLS_S_HS_SECRET - TLS_HI_BASE)
    mov x2, x24
    bl tls13_finished_mac
    mov x3, x0
    mov x0, x23
    mov x1, #20
    mov x2, x24
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err_code
    // Derive app secrets (c_ap -> sp+160, s_ap -> sp+208)
    mov x0, x23
    add x1, sp, #160
    add x2, sp, #208
    bl tls13_app_schedule
    // Expected client Finished (c_hs at TLS_MASTER_SECRET)
    mov x0, x23
    add x1, x23, #TLS_MASTER_SECRET
    add x2, sp, #496
    bl tls13_finished_mac
    mov x26, x0             // expected fin_len
    mov x0, x23
    mov x1, x24
    mov x2, #256
    mov x3, #1
    bl tls_recv_hs
    cmp x0, #0
    b.lt .Lhs_err_code
    cmp x1, #20
    b.ne .Lhs_err_unexp
    cmp x0, x26
    b.ne .Lhs_err_mac
    mov x0, x24
    add x1, sp, #496
    mov x2, x26
    bl pe_ct_memcmp
    cbnz x0, .Lhs_err_mac
    // Save app secrets (#155) & switch to application keys!
    mov x0, x23
    add x1, sp, #160
    add x2, sp, #208
    bl tls13_save_app_secrets
    mov x0, x23
    add x1, sp, #160
    add x2, sp, #208
    bl tls13_set_keys
    ldr x9, [x23, #TLS_IS_DTLS]
    cbz x9, 34f
    mov x9, #3
    str x9, [x23, #TLS_WRITE_EPOCH]
    str x9, [x23, #TLS_READ_EPOCH]
34: mov x0, #0
    b .Lhs_ret

    // --- SERVER TLS 1.2 / DTLS 1.2 / TLS 1.1 / TLS 1.0 / DTLS 1.0 / SSL 3.0 ---
.Lhs_srv_legacy:
    // Select cipher strictly from client's offered cipher_suites (#153, #89, #683)
    ldr x13, [sp, #296]     // cs_mask
    cmp x27, #0x0303
    b.eq 39f
    mov x10, #0xFEFD
    cmp x27, x10
    b.eq 39f
    cmp x27, #0x0300
    b.eq 395f
    // TLS 1.0 / 1.1 / DTLS 1.0 -> require 0x002F (bit 7)
    tst x13, #(1 << 7)
    b.eq .Lhs_err_hs
    mov x9, #0x002F
    b 40f
395: // SSL 3.0 -> require 0x0005 (bit 8)
    tst x13, #(1 << 8)
    b.eq .Lhs_err_hs
    mov x9, #0x0005
    b 40f
39: // TLS 1.2 / DTLS 1.2: match server cert key_type (RSA=2 -> C02F/C030; ECDSA/Ed25519 -> C02B/C02C)
    add x14, x23, #TLS_HI_BASE
    ldr x10, [x14, #(TLS_KEY_TYPE - TLS_HI_BASE)]
    cmp x10, #2
    b.eq 392f
    mov x9, #0xC02B
    tst x13, #(1 << 3)
    b.ne 40f
    mov x9, #0xC02C
    tst x13, #(1 << 4)
    b.ne 40f
    b .Lhs_err_hs
392: mov x9, #0xC02F
    tst x13, #(1 << 5)
    b.ne 40f
    mov x9, #0xC030
    tst x13, #(1 << 6)
    b.ne 40f
    b .Lhs_err_hs

40: str x9, [x23, #TLS_CIPHER]
    // 1. ServerHello: ver16, server_random32, sid_len=0, cipher16, comp=0 (38B)
    //    + optional renegotiation_info (ONLY if client offered 0x00FF or ext 0xFF01, #153!)
    //    + optional extended_master_secret (if client offered ext 0x0017, #683!)
    lsr w10, w27, #8
    strb w10, [x24, #0]
    strb w27, [x24, #1]
    add x0, x24, #2
    add x1, x23, #TLS_SERVER_RANDOM
    mov x2, #32
    bl pe_memcpy
    strb wzr, [x24, #34]
    ldr x9, [x23, #TLS_CIPHER]
    lsr w10, w9, #8
    strb w10, [x24, #35]
    strb w9, [x24, #36]
    strb wzr, [x24, #37]
    mov x25, #38
    cmp x27, #0x0300
    b.eq 403f
    ldr x11, [x23, #TLS_FLAGS]
    tst x11, #(TLS_FLAG_HAS_RI | TLS_FLAG_EMS)
    b.eq 403f
    mov x26, x25            // ext_total_len offset
    add x25, x25, #2
    tst x11, #TLS_FLAG_HAS_RI
    b.eq 401f
    // FF 01 00 01 00 (5B)
    mov w10, #0xFF
    strb w10, [x24, x25]
    add x25, x25, #1
    mov w10, #0x01
    strb w10, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w10, #0x01
    strb w10, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
401: tst x11, #TLS_FLAG_EMS
    b.eq 402f
    // 00 17 00 00 (4B)
    strb wzr, [x24, x25]
    add x25, x25, #1
    mov w10, #0x17
    strb w10, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
    strb wzr, [x24, x25]
    add x25, x25, #1
402: add x9, x26, #2
    sub x10, x25, x9        // ext_len
    lsr w12, w10, #8
    strb w12, [x24, x26]
    add x26, x26, #1
    strb w10, [x24, x26]
403: mov x0, x23
    mov x1, #2
    mov x2, x24
    mov x3, x25
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err_code

    // 2. Certificate (type 11, full chain #89)
    mov x0, x23
    mov x1, x24
    mov x2, #0              // is_tls13 = 0
    bl tls_build_cert_msg
    mov x3, x0
    mov x0, x23
    mov x1, #11
    mov x2, x24
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err_code

    // 3. ServerKeyExchange (type 12: 03 00 1D 20 || srv_pub32 || signed(cr||sr||params36) #89)
    mov w9, #3
    strb w9, [x24, #0]
    strb wzr, [x24, #1]
    mov w9, #0x1D
    strb w9, [x24, #2]
    mov w9, #32
    strb w9, [x24, #3]
    add x0, x24, #4
    add x1, sp, #96
    mov x2, #32
    bl pe_memcpy
    add x0, sp, #336
    add x1, x23, #TLS_CLIENT_RANDOM
    mov x2, #64
    bl pe_memcpy
    add x0, sp, #400
    mov x1, x24
    mov x2, #36
    bl pe_memcpy
    mov x0, x23
    add x1, sp, #336
    mov x2, #100
    add x3, x24, #36
    mov x4, #0              // is_tls13 = 0
    bl tls_sign_server_msg
    cmp x0, #0
    b.lt .Lhs_err_int
    add x3, x0, #36
    mov x0, x23
    mov x1, #12
    mov x2, x24
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err_code

    // 4. ServerHelloDone (type 14, len 0)
    mov x0, x23
    mov x1, #14
    mov x2, x24
    mov x3, #0
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err_code

    // 5. Recv ClientKeyExchange (type 16: len8=32, cli_pub32)
    mov x0, x23
    mov x1, x24
    mov x2, #512
    mov x3, #1
    bl tls_recv_hs
    cmp x0, #0
    b.lt .Lhs_err_code
    cmp x1, #16
    b.ne .Lhs_err_unexp
    cmp x0, #33
    b.lt .Lhs_err_dec
    ldrb w9, [x24, #0]
    cmp w9, #32
    b.ne .Lhs_err_dec
    add x0, sp, #160
    add x1, sp, #64
    add x2, x24, #1
    bl pe_x25519_raw
    cmp x0, #0
    b.lt .Lhs_err_ill           // H8: reject all-zero X25519 shared secret!
    mov x0, x23
    add x1, sp, #160
    mov x2, #32
    bl tls_legacy_derive

    // 6. Wait for client ChangeCipherSpec (0x14)
    mov x0, x23
    mov x1, x24
    mov x2, #64
    bl tls_recv_record
    cmp x0, #0
    b.lt .Lhs_err_code
    cmp x1, #0x15
    b.eq .Lhs_leg_alert
    cmp x0, #1
    b.lt .Lhs_err_dec
    cmp x1, #0x14
    b.ne .Lhs_err_unexp
    ldr x9, [x23, #TLS_ENC_ACTIVE]
    orr x9, x9, #2
    str x9, [x23, #TLS_ENC_ACTIVE]
    str xzr, [x23, #TLS_READ_SEQ]
    ldr x9, [x23, #TLS_IS_DTLS]
    cbz x9, 41f
    mov x9, #1
    str x9, [x23, #TLS_READ_EPOCH]
41: mov x0, x23
    mov x1, #0
    add x2, sp, #160
    bl tls_legacy_fin_data
    mov x25, x0
    mov x0, x23
    mov x1, x24
    mov x2, #128
    mov x3, #1
    bl tls_recv_hs
    cmp x0, #0
    b.lt .Lhs_err_code
    cmp x1, #20
    b.ne .Lhs_err_unexp
    cmp x0, x25
    b.ne .Lhs_err_mac
    mov x0, x24
    add x1, sp, #160
    mov x2, x25
    bl pe_ct_memcmp
    cbnz x0, .Lhs_err_mac

    // 7. Send server ChangeCipherSpec + server Finished
    mov x0, x23
    bl tls_send_ccs
    cmp x0, #0
    b.lt .Lhs_err_code
    ldr x9, [x23, #TLS_ENC_ACTIVE]
    orr x9, x9, #1
    str x9, [x23, #TLS_ENC_ACTIVE]
    str xzr, [x23, #TLS_WRITE_SEQ]
    ldr x9, [x23, #TLS_IS_DTLS]
    cbz x9, 42f
    mov x9, #1
    str x9, [x23, #TLS_WRITE_EPOCH]
42: mov x0, x23
    mov x1, #1
    add x2, sp, #160
    bl tls_legacy_fin_data
    mov x3, x0
    mov x0, x23
    mov x1, #20
    add x2, sp, #160
    mov x4, #1
    bl tls_send_hs
    cmp x0, #0
    b.lt .Lhs_err_code
    mov x0, #0
    b .Lhs_ret

.Lhs_leg_alert:
    cmp x0, #2
    b.lo .Lhs_err_io
    ldrb w9, [x24, #1]
    add x0, x9, #1000
    neg x0, x0
    b .Lhs_ret

.Lhs_err_ver:
    mov x0, #TLS_ERR_PROTO_VER
    b .Lhs_err_code
.Lhs_err_hs:
    mov x0, #TLS_ERR_HS_FAIL
    b .Lhs_err_code
.Lhs_err_mac:
    mov x0, #TLS_ERR_BAD_MAC
    b .Lhs_err_code
.Lhs_err_ovf:
    mov x0, #TLS_ERR_OVERFLOW
    b .Lhs_err_code
.Lhs_err_dec:
    mov x0, #TLS_ERR_DECODE
    b .Lhs_err_code
.Lhs_err_unexp:
    mov x0, #TLS_ERR_UNEXPECTED
    b .Lhs_err_code
.Lhs_err_ill:
    mov x0, #TLS_ERR_ILLEGAL
    b .Lhs_err_code
.Lhs_err_int:
    mov x0, #TLS_ERR_INTERNAL
    b .Lhs_err_code
.Lhs_err_io:    mov x0, #TLS_ERR_IO
.Lhs_err_code:
    mov x1, x0
    mov x0, x23
    bl tls_fail_alert
.Lhs_ret:
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #672
    ret

// ============================================================================
// 7. Application Data Helpers (Non-Blocking #156 & TLS 1.3 KeyUpdate #155)
// ============================================================================
// tls_app_send(x0=conn, x1=buf, x2=len) -> x0=sent | TLS_ERR_AGAIN(-11) | <0
tls_app_send:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    mov x23, x0
    mov x24, x1
    mov x25, x2
    mov x26, #0

    // Resume any interrupted non-blocking write first (#156)
    add x14, x23, #TLS_HI_BASE
    ldr x9, [x14, #(TLS_TX_PEND_LEN - TLS_HI_BASE)]
    cbz x9, 1f
    mov x0, x23
    bl tls_io_flush_pending
    cmp x0, #0
    b.lt 9f                 // Still EAGAIN (-11) or I/O error
    add x14, x23, #TLS_HI_BASE
    ldr x10, [x14, #(TLS_TX_PEND_APP - TLS_HI_BASE)]
    str xzr, [x14, #(TLS_TX_PEND_APP - TLS_HI_BASE)]
    cbz x10, 1f
    cmp x10, x25
    b.lo 05f
    mov x0, x25             // Flushed the retried buffer completely!
    b 9f
05: mov x26, x10

1:  cmp x26, x25
    b.hs 2f
    sub x3, x25, x26
    mov x9, #16384
    ldr x10, [x23, #TLS_NEG_VER]
    cmp x10, #0x0002
    mov x11, #16368
    csel x9, x11, x9, eq        // SSL 2.0 max plaintext = 16368 (#748)
    cmp x3, x9
    csel x3, x9, x3, hi
    mov x0, x23
    mov x1, #0x17
    add x2, x24, x26
    str x3, [sp, #-16]!
    bl tls_send_record
    ldr x3, [sp], #16
    cmp x0, #0
    b.ge 15f
    cmn x0, #11             // TLS_ERR_AGAIN (#156)
    b.ne 9f
    add x14, x23, #TLS_HI_BASE
    str x3, [x14, #(TLS_TX_PEND_APP - TLS_HI_BASE)]
    cbnz x26, 2f            // Already sent earlier chunk(s); return progress!
    mov x0, #TLS_ERR_AGAIN
    b 9f
15: add x26, x26, x3
    b 1b
2:  mov x0, x26
9:  ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tls_app_recv(x0=conn, x1=out_buf, x2=max_len) -> x0=nread | 0(EOF) | TLS_ERR_AGAIN(-11) | <0
// Handles TLS 1.3 post-handshake NewSessionTicket (4) & KeyUpdate (24) (#155) + non-blocking EAGAIN (#156).
tls_app_recv:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x23, x24, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x23, x0
    mov x24, x1
    mov x25, x2

1:  // Serve from buffered decrypted app data first
    ldr x9, [x23, #TLS_RX_LEN]
    ldr x10, [x23, #TLS_RX_POS]
    sub x11, x9, x10
    cbz x11, 2f
    cmp x11, x25
    csel x26, x25, x11, hi
    mov x0, x24
    mov x14, #TLS_RX_BUF
    add x1, x23, x14
    add x1, x1, x10
    mov x2, x26
    bl pe_memcpy
    ldr x10, [x23, #TLS_RX_POS]
    add x10, x10, x26
    ldr x9, [x23, #TLS_RX_LEN]
    cmp x10, x9
    b.lo 11f
    str xzr, [x23, #TLS_RX_LEN]
    str xzr, [x23, #TLS_RX_POS]
    b 12f
11: str x10, [x23, #TLS_RX_POS]
12: mov x0, x26
    b 9f

2:  // Read next record into TLS_RX_BUF (bound consecutive CCS skips to max 2, H10)
    mov x26, #0
20: mov x0, x23
    mov x14, #TLS_RX_BUF
    add x1, x23, x14
    mov x2, #18432
    bl tls_recv_record
    cmp x0, #0
    b.lt 9f                 // Preserves TLS_ERR_AGAIN(-11), TLS_ERR_BAD_MAC(-4), TLS_ERR_IO(-1)!
    cmp x1, #0x14           // skip stray CCS (max 2)
    b.ne 21f
    add x26, x26, #1
    cmp x26, #2
    b.hi .Lar_unexp
    b 20b
21: mov x26, #0
    cmp x1, #0x15           // Alert
    b.eq 7f
    cmp x1, #0x16           // Post-handshake (TLS 1.3 KeyUpdate / NewSessionTicket, #155)
    b.eq .Lar_post_hs
    cmp x1, #0x17           // Application Data
    b.ne .Lar_unexp
    cbz x0, 2b
    str x0, [x23, #TLS_RX_LEN]
    str xzr, [x23, #TLS_RX_POS]
    b 1b

.Lar_post_hs:
    // Only valid in TLS 1.3 / DTLS 1.3!
    ldr x9, [x23, #TLS_NEG_VER]
    cmp x9, #0x0304
    b.eq 30f
    mov x10, #0xFEFC
    cmp x9, x10
    b.ne .Lar_unexp
30: mov x27, x0             // rec_len
    mov x28, #0             // off = 0
    ldr x9, [x23, #TLS_IS_DTLS]
    mov x26, #4
    mov x10, #12
    cmp x9, #0
    csel x26, x10, x26, ne  // hs_hdr_sz (4 or 12)
31: cmp x28, x27
    b.hs 2b                 // Processed all post-HS messages in record -> read next record
    add x9, x28, x26
    cmp x9, x27
    b.hi .Lar_decode
    mov x14, #TLS_RX_BUF
    add x10, x23, x14
    add x10, x10, x28       // msg_ptr
    ldrb w11, [x10, #0]     // htype
    ldrb w12, [x10, #1]
    ldrb w13, [x10, #2]
    ldrb w14, [x10, #3]
    orr w12, w13, w12, lsl #8
    orr w12, w14, w12, lsl #8 // hlen
    add x9, x9, x12
    cmp x9, x27
    b.hi .Lar_decode
    cmp w11, #4             // NewSessionTicket -> skip
    b.eq 35f
    cmp w11, #24            // KeyUpdate (RFC 8446 §4.6.3, #155)
    b.ne .Lar_unexp
    cmp x12, #1
    b.ne .Lar_decode
    ldrb w13, [x10, x26]    // update_requested (0 or 1)
    cmp w13, #1
    b.hi .Lar_illegal
    // Update read traffic key immediately!
    stp x9, x13, [sp, #-16]!
    mov x0, x23
    mov x1, #0              // is_write = 0 (read key)
    bl tls13_key_update
    ldp x9, x13, [sp], #16
    cbz w13, 35f
    // Peer requested update_requested(1): send KeyUpdate(0) with OLD write key, then update write key!
    str x9, [sp, #-16]!
    sub sp, sp, #16
    strb wzr, [sp]          // update_not_requested = 0
    mov x0, x23
    mov x1, #24
    mov x2, sp
    mov x3, #1
    mov x4, #0              // add_tr = 0
    bl tls_send_hs
    add sp, sp, #16
    ldr x9, [sp], #16
    cmp x0, #0
    b.lt 9f
    str x9, [sp, #-16]!
    mov x0, x23
    mov x1, #1              // is_write = 1 (write key)
    bl tls13_key_update
    ldr x9, [sp], #16
35: mov x28, x9
    b 31b

.Lar_unexp:
    mov x0, x23
    mov x1, #TLS_ERR_UNEXPECTED
    bl tls_fail_alert
    b 9f
.Lar_decode:
    mov x0, x23
    mov x1, #TLS_ERR_DECODE
    bl tls_fail_alert
    b 9f
.Lar_illegal:
    mov x0, x23
    mov x1, #TLS_ERR_ILLEGAL
    bl tls_fail_alert
    b 9f

7:  // Alert record: close_notify (desc=0) -> 0 (EOF), fatal alert -> -(1000+desc)
    cmp x0, #2
    b.lo 71f
    mov x14, #TLS_RX_BUF
    add x10, x23, x14
    ldrb w9, [x10, #0]      // level
    ldrb w11, [x10, #1]     // desc
    cbz w11, 71f
    cmp w9, #2
    b.ne 71f
    add x0, x11, #1000
    neg x0, x0
    b 9f
71: mov x0, #0
9:  ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x23, x24, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// 8. Dispatch Handlers for Ops 32..46 (tls.*)
// ============================================================================
// Op 32: tls.connect(host: str, port: i64) -> handle (default TLS 1.2..1.3)
.Lpe_op_tls_connect:
    mov x24, #0x0303
    mov x25, #0x0304
    mov x26, #0
    b .Lpe_tls_conn_go

// Op 33: tls.connectVersion(host: str, port: i64, minVer: i64, maxVer: i64) -> handle
.Lpe_op_tls_connect_ver:
    ldr x0, [x19, #32]
    ldr x1, [x19, #48]
    mov x2, #0
    bl tls_validate_ver_range
    cmp x0, #0
    b.lt .Lpe_ret
    mov x24, x1
    mov x25, x2
    mov x26, #0
    b .Lpe_tls_conn_go

// Op 43: tls.dtlsConnect(host: str, port: i64, minVer: i64, maxVer: i64) -> handle
.Lpe_op_dtls_connect:
    ldr x0, [x19, #32]
    ldr x1, [x19, #48]
    mov x2, #1
    bl tls_validate_ver_range
    cmp x0, #0
    b.lt .Lpe_ret
    mov x24, x1
    mov x25, x2
    mov x26, #1

.Lpe_tls_conn_go:
    mov x0, #0x544C
    bl tls_alloc_obj
    cmp x0, #0
    b.lt .Lpe_ret
    mov x27, x0             // handle
    mov x28, x1             // conn
    str xzr, [x28, #TLS_IS_SERVER]
    str x26, [x28, #TLS_IS_DTLS]
    str x24, [x28, #TLS_MIN_VER]
    str x25, [x28, #TLS_MAX_VER]
    ldr x0, [x19, #0]       // host
    ldr x1, [x19, #16]      // port
    mov x2, x26             // is_udp
    add x3, x28, #TLS_PEER_SA
    add x4, x28, #TLS_PEER_SALEN
    bl tls_sock_connect
    cmp x0, #0
    b.lt .Lpe_tls_conn_fail
    str x0, [x28, #TLS_FD]
    mov x0, x28
    ldr x1, [x19, #0]
    bl tls_handshake_client
    cmp x0, #0
    b.lt .Lpe_tls_conn_fail_fd
    mov x0, x27
    b .Lpe_ret
.Lpe_tls_conn_fail_fd:
    mov x24, x0             // preserve exact negative error code (#557)!
    ldr x0, [x28, #TLS_FD]
    bl tls_close_fd
    mov x0, x24
.Lpe_tls_conn_fail:
    mov x24, x0
    mov x0, x27
    bl tls_free_obj
    mov x0, x24
    b .Lpe_ret

// Op 34: tls.listen(addr, port, certPem, keyPem) -> srv_handle (default TLS 1.2..1.3)
.Lpe_op_tls_listen:
    mov x24, #0x0303
    mov x25, #0x0304
    mov x26, #0
    b .Lpe_tls_lstn_go

// Op 35: tls.listenVersion(addr, port, certPem, keyPem, minVer, maxVer) -> srv_handle
.Lpe_op_tls_listen_ver:
    ldr x0, [x19, #64]
    ldr x1, [x19, #80]
    mov x2, #0
    bl tls_validate_ver_range
    cmp x0, #0
    b.lt .Lpe_ret
    mov x24, x1
    mov x25, x2
    mov x26, #0
    b .Lpe_tls_lstn_go

// Op 44: tls.dtlsListen(addr, port, certPem, keyPem, minVer, maxVer) -> srv_handle
.Lpe_op_dtls_listen:
    ldr x0, [x19, #64]
    ldr x1, [x19, #80]
    mov x2, #1
    bl tls_validate_ver_range
    cmp x0, #0
    b.lt .Lpe_ret
    mov x24, x1
    mov x25, x2
    mov x26, #1

.Lpe_tls_lstn_go:
    mov x0, #0x544D
    bl tls_alloc_obj
    cmp x0, #0
    b.lt .Lpe_ret
    mov x27, x0
    mov x28, x1
    mov x9, #1
    str x9, [x28, #TLS_IS_SERVER]
    str x26, [x28, #TLS_IS_DTLS]
    str x24, [x28, #TLS_MIN_VER]
    str x25, [x28, #TLS_MAX_VER]
    // Setup & validate cert/key BEFORE binding socket (#89)!
    mov x0, x28
    ldr x1, [x19, #32]      // certPem
    ldr x2, [x19, #48]      // keyPem
    bl pe_tls_setup_cert
    cmp x0, #0
    b.lt .Lpe_tls_lstn_key_err
    ldr x0, [x19, #0]       // addr
    ldr x1, [x19, #16]      // port
    mov x2, x26             // is_udp
    bl tls_sock_listen
    cmp x0, #0
    b.lt .Lpe_tls_conn_fail
    str x0, [x28, #TLS_FD]
    mov x0, x27
    b .Lpe_ret
.Lpe_tls_lstn_key_err:
    mov x0, #TLS_ERR_INTERNAL
    b .Lpe_tls_conn_fail

// Helper: copy server cert/key/chain fields from srv(x23) to conn(x28) (#89)
.Ltls_copy_srv_cert:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    add x0, x28, #TLS_KEY_PRIV
    add x1, x23, #TLS_KEY_PRIV
    mov x2, #1096
    bl pe_memcpy
    add x14, x23, #TLS_HI_BASE
    add x15, x28, #TLS_HI_BASE
    ldr x9,  [x14, #(TLS_RSA_KEY_PTR - TLS_HI_BASE)]
    str x9,  [x15, #(TLS_RSA_KEY_PTR - TLS_HI_BASE)]
    ldr x9,  [x14, #(TLS_KEY_TYPE - TLS_HI_BASE)]
    str x9,  [x15, #(TLS_KEY_TYPE - TLS_HI_BASE)]
    ldr x9,  [x14, #(TLS_CHAIN_PTR - TLS_HI_BASE)]
    str x9,  [x15, #(TLS_CHAIN_PTR - TLS_HI_BASE)]
    ldr x9,  [x14, #(TLS_CHAIN_CNT - TLS_HI_BASE)]
    str x9,  [x15, #(TLS_CHAIN_CNT - TLS_HI_BASE)]
    ldp x29, x30, [sp], #16
    ret

// Op 36: tls.accept(srv) -> conn_handle
.Lpe_op_tls_accept:
    ldr x0, [x19, #0]
    bl tls_get_obj
    cbz x0, .Lpe_ret_neg1
    mov x23, x0
    ldr x0, [x23, #TLS_FD]
    mov x1, #0
    mov x2, #0
    mov x3, #0
    mov x4, #0
    mov x5, #0
    mov x8, #202
    mov x16, #30
    bl pe_syscall6
    cmp x0, #0
    b.lt .Lpe_ret_neg1
    mov x24, x0             // cli_fd
    mov x0, #0x544C
    bl tls_alloc_obj
    cmp x0, #0
    b.lt 7f
    mov x27, x0
    mov x28, x1
    str x24, [x28, #TLS_FD]
    mov x9, #1
    str x9, [x28, #TLS_IS_SERVER]
    str xzr, [x28, #TLS_IS_DTLS]
    ldr x9, [x23, #TLS_MIN_VER]
    ldr x10, [x23, #TLS_MAX_VER]
    str x9, [x28, #TLS_MIN_VER]
    str x10, [x28, #TLS_MAX_VER]
    bl .Ltls_copy_srv_cert
    mov x0, x28
    bl tls_handshake_server
    cmp x0, #0
    b.lt .Lpe_tls_conn_fail_fd
    mov x0, x27
    b .Lpe_ret
7:  mov x0, x24
    bl tls_close_fd
    b .Lpe_ret_neg1

// Op 45: tls.dtlsAccept(srv) -> conn_handle
.Lpe_op_dtls_accept:
    ldr x0, [x19, #0]
    bl tls_get_obj
    cbz x0, .Lpe_ret_neg1
    mov x23, x0
    mov x0, #0x544C
    bl tls_alloc_obj
    cmp x0, #0
    b.lt .Lpe_ret_neg1
    mov x27, x0
    mov x28, x1
    ldr x9, [x23, #TLS_FD]
    str x9, [x28, #TLS_FD]
    mov x9, #1
    str x9, [x28, #TLS_IS_SERVER]
    str x9, [x28, #TLS_IS_DTLS]
    mov x9, #TLS_FLAG_SHARED_FD // Only dtlsAccept shares listener's fd (#539)!
    str x9, [x28, #TLS_FLAGS]
    ldr x9, [x23, #TLS_MIN_VER]
    ldr x10, [x23, #TLS_MAX_VER]
    str x9, [x28, #TLS_MIN_VER]
    str x10, [x28, #TLS_MAX_VER]
    bl .Ltls_copy_srv_cert
    mov x0, x28
    bl tls_handshake_server
    cmp x0, #0
    b.lt .Lpe_tls_conn_fail
    mov x0, x27
    b .Lpe_ret

// Op 46: tls.wrapFd(fd, isServer, hostOrCert, keyPem, minVer, maxVer) -> conn_handle (#539, #684)
.Lpe_op_tls_wrap_fd:
    ldr x24, [x19, #64]     // minVer
    ldr x25, [x19, #80]     // maxVer
    // Detect DTLS BEFORE applying defaults: minVer >= 0xFE00 || maxVer >= 0xFE00 (#539)
    mov x26, #0
    mov x9, #0xFE00
    cmp x24, x9
    b.hs 01f
    cmp x25, x9
    b.lo 02f
01: mov x26, #1
02: mov x0, x24
    mov x1, x25
    mov x2, x26
    bl tls_validate_ver_range
    cmp x0, #0
    b.lt .Lpe_ret
    mov x24, x1
    mov x25, x2
    mov x0, #0x544C
    bl tls_alloc_obj
    cmp x0, #0
    b.lt .Lpe_ret
    mov x27, x0
    mov x28, x1
    ldr x9, [x19, #0]       // fd
    str x9, [x28, #TLS_FD]
    ldr x23, [x19, #16]     // isServer
    str x23, [x28, #TLS_IS_SERVER]
    str x26, [x28, #TLS_IS_DTLS]
    str x24, [x28, #TLS_MIN_VER]
    str x25, [x28, #TLS_MAX_VER]
    // NOTE: TLS_FLAG_SHARED_FD stays 0 so tls.close() closes wrapped DTLS server sockets (#539)!
    cbnz x23, 3f
    mov x0, x28
    ldr x1, [x19, #32]
    bl tls_handshake_client
    b 4f
3:  mov x0, x28
    ldr x1, [x19, #32]
    ldr x2, [x19, #48]
    bl pe_tls_setup_cert
    cmp x0, #0
    b.lt .Lpe_tls_lstn_key_err
    mov x0, x28
    bl tls_handshake_server
4:  cmp x0, #0
    b.lt .Lpe_tls_conn_fail
    mov x0, x27
    b .Lpe_ret

// Op 37: tls.send(conn, data: str) -> nsent
.Lpe_op_tls_send:
    ldr x0, [x19, #0]
    bl tls_get_obj
    cbz x0, .Lpe_ret_neg1
    mov x23, x0
    ldr x24, [x19, #16]
    mov x0, x24
    bl pe_strlen
    mov x2, x0
    mov x0, x23
    mov x1, x24
    bl tls_app_send
    b .Lpe_ret

// Op 38: tls.sendBytes(conn, buf: u8[], len: i64) -> nsent
.Lpe_op_tls_send_bytes:
    ldr x0, [x19, #0]
    bl tls_get_obj
    cbz x0, .Lpe_ret_neg1
    mov x23, x0
    ldr x1, [x19, #16]      // buf
    ldr x9, [x19, #24]      // buf_cap
    ldr x2, [x19, #32]      // len
    cmp x2, x9
    csel x2, x9, x2, hi
    mov x0, x23
    bl tls_app_send
    b .Lpe_ret

// Op 39: tls.recv(conn, maxLen: i64) -> str
.Lpe_op_tls_recv:
    ldr x0, [x19, #0]
    bl tls_get_obj
    cbz x0, .Lpe_tls_empty_str
    mov x23, x0
    ldr x24, [x19, #16]
    cmp x24, #1
    b.ge 1f
    mov x24, #1
1:  add x0, x24, #1
    blr x20
    mov x25, x0
    cbz x25, .Lpe_tls_empty_str
    mov x0, x23
    mov x1, x25
    mov x2, x24
    bl tls_app_recv
    cmp x0, #0
    b.le .Lpe_tls_empty_str
    strb wzr, [x25, x0]
    mov x0, x25
    b .Lpe_ret
.Lpe_tls_empty_str:
    mov x0, #1
    blr x20
    strb wzr, [x0]
    b .Lpe_ret

// Op 40: tls.recvBytes(conn, buf: u8[]) -> nread | 0 | TLS_ERR_AGAIN(-11) | <0
.Lpe_op_tls_recv_bytes:
    ldr x0, [x19, #0]
    bl tls_get_obj
    cbz x0, .Lpe_ret_neg1
    ldr x1, [x19, #16]
    ldr x2, [x19, #24]
    bl tls_app_recv
    b .Lpe_ret

// Op 41: tls.protocolVersion(conn) -> version (0x0002..0x0304 / 0xFEFF..0xFEFC)
.Lpe_op_tls_version:
    ldr x0, [x19, #0]
    bl tls_get_obj
    cbz x0, .Lpe_ret_neg1
    ldr x0, [x0, #TLS_NEG_VER]
    b .Lpe_ret

// Op 42: tls.close(conn) -> 0
.Lpe_op_tls_close:
    ldr x24, [x19, #0]
    mov x0, x24
    bl tls_get_obj
    cbz x0, .Lpe_ret_neg1
    mov x23, x0
    // Send close_notify if active non-SSL2 connection
    ldr x9, [x23, #TLS_MAGIC]
    mov x10, #0x544C
    cmp x9, x10
    b.ne 1f
    ldr x9, [x23, #TLS_NEG_VER]
    cmp x9, #0x0002
    b.eq 1f
    ldr x9, [x23, #TLS_ENC_ACTIVE]
    tst x9, #1
    b.eq 1f
    mov x0, x23
    mov x1, #1
    mov x2, #0
    bl tls_send_alert
1:  // Skip close(fd) ONLY if conn shares listener's UDP fd (TLS_FLAG_SHARED_FD, #539)!
    ldr x9, [x23, #TLS_FLAGS]
    tst x9, #TLS_FLAG_SHARED_FD
    b.ne 3f
    ldr x0, [x23, #TLS_FD]
    bl tls_close_fd
3:  mov x0, x24
    bl tls_free_obj
    mov x0, #0
    b .Lpe_ret
